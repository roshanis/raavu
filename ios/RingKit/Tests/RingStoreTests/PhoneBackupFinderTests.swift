// RingStoreTests: finding and looking into the copies of an earlier install (issue 298). The phone, the copies and the
// folder are made up; the sealer is a stand-in, so this runs on Linux too.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class PhoneBackupFinderTests: XCTestCase {
    private var root: URL!
    private let key = BackupRecoveryCode.new().key
    private let file = "ring-phone-2026-11-19.db.gz"

    override func setUpWithError() throws { root = try ImportFixtures.tempDirectory() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: - The listing

    func testTheNewestCopyComesFirst() {
        let found = FoundBackup.all(in: [
            "ring-phone-2026-11-17.db", "ring-phone-2026-11-19.set-aside-1.db.gz", "ring-phone-2026-11-19.db.gz",
            ".ring-phone-2026-11-20.db.gz.icloud", "ring-phone-2026-11-19.set-aside-3.db.gz", "ring-phone-2026-11-18.db.gz",
            ".ring-phone-2026-11-18.set-aside-2.db.icloud",
        ])
        XCTAssertEqual(found.map(\.fileName), [
            "ring-phone-2026-11-20.db.gz", "ring-phone-2026-11-19.db.gz", "ring-phone-2026-11-19.set-aside-3.db.gz",
            "ring-phone-2026-11-19.set-aside-1.db.gz", "ring-phone-2026-11-18.db.gz", "ring-phone-2026-11-18.set-aside-2.db",
            "ring-phone-2026-11-17.db",
        ])
        XCTAssertEqual(found.map(\.needsDownload), [true, false, false, false, false, true, false])
        XCTAssertEqual(found.map(\.setAside), [nil, nil, 3, 1, nil, 2, nil])
    }

    func testAnythingElseIsNoCopy() {
        XCTAssertEqual(FoundBackup.all(in: [
            "ring-2026-11-19.db.gz", ".ring-phone-2026-11-19.db.gz.tmp", "ring-phone-2026-11-19.db.gz.tmp", "ring-phone-2026-11-31.db.gz",
            "ring-phone-2026-11-19.set-aside-10.db.gz", "ring-phone-2026-11-19.set-aside-1.db.gz.txt", "ring-phone-2026-11-19 2.db.gz",
            "roshi-ring-backups.json", "ring-phone-", "", ".icloud", "ring-phone-2026-11-19.set-aside-.db.gz",
        ]), [])
    }

    /// While iCloud brings a file, both it and its stand-in can be listed.
    func testAFileAndItsStandInAreOneCopy() {
        for names in [[file, ".\(file).icloud"], [".\(file).icloud", file]] {
            XCTAssertEqual(FoundBackup.all(in: names).map(\.needsDownload), [false])
        }
    }

    // MARK: - Looking into a copy

    private func makeCopy(_ phone: RingDatabase? = nil, files: [String: Data] = [:]) throws -> PhoneBackupCopy {
        let phone = try phone ?? BackupSnapshotTests.makePhoneDatabase(at: root.appendingPathComponent("ring.db").path)
        return try phone.writeBackup(toPath: root.appendingPathComponent(file).path, files: files)
    }

    private func look(_ path: String, keys: [Data]) throws -> PhoneBackupLook {
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        // Nothing unpacked stays behind, whatever became of it.
        defer { XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), before) }
        return try PhoneBackupLook.read(path, keys: keys, sealer: XORSealer())
    }

    private func problem(_ path: String, keys: [Data]) -> PhoneBackupLook.Problem? {
        do {
            _ = try look(path, keys: keys)
            return nil
        } catch { return error as? PhoneBackupLook.Problem }
    }

    func testFromWhenToWhenACopyGoes() throws {
        let plain = try makeCopy(files: ["day-tags.json": Data("{}".utf8)])
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: XORSealer())
        let seen = try look(locked.path, keys: [BackupRecoveryCode.new().key, key])
        XCTAssertEqual([seen.firstDay.iso, seen.lastDay.iso], ["2026-11-17", "2026-11-18"])
        XCTAssertEqual(seen.nights, 1)
        XCTAssertEqual(seen.keyID, BackupLock.keyID(key))
        XCTAssertEqual([seen.fileSHA256, "\(seen.bytes)"], [locked.sha256, "\(locked.bytes)"])
        // From before copies were locked, compressed or not.
        XCTAssertNil(try look(plain.path, keys: []).keyID)
        let old = root.appendingPathComponent("ring-phone-2026-11-18.db").path
        try BackupGzip.decompress(from: plain.path, to: old)
        XCTAssertEqual(try look(old, keys: []).lastDay.iso, "2026-11-18")
    }

    func testWhyACopyCantBeLookedInto() throws {
        let plain = try makeCopy()
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: XORSealer())
        XCTAssertEqual(problem(locked.path, keys: []), .noKey(BackupLock.keyID(key)))
        var bytes = try Data(contentsOf: URL(fileURLWithPath: locked.path))
        func changed(_ change: (inout Data) -> Void) throws -> String {
            var made = bytes
            change(&made)
            let path = root.appendingPathComponent("ring-phone-2026-11-17.db.gz").path
            try made.write(to: URL(fileURLWithPath: path))
            return path
        }
        XCTAssertEqual(problem(try changed { $0[60] ^= 1 }, keys: [key]), .damaged)
        XCTAssertEqual(problem(try changed { $0 = $0.prefix(20) }, keys: [key]), .damaged)
        XCTAssertEqual(problem(try changed { $0[4] = 2 }, keys: [key]), .newerVersion)
        XCTAssertEqual(problem(try changed { $0[5] = 2 }, keys: [key]), .password)
        XCTAssertEqual(problem(try changed { $0 = Data("hello".utf8) }, keys: [key]), .damaged)
        XCTAssertEqual(problem(try changed { $0 = Data() }, keys: [key]), .damaged)
        bytes = try Data(contentsOf: URL(fileURLWithPath: plain.path))
        XCTAssertEqual(problem(try changed { $0 = $0.dropLast(40) }, keys: []), .damaged)
        XCTAssertEqual(problem(root.appendingPathComponent("gone.db.gz").path, keys: []), .notRead)
    }

    func testACopyWithoutAReadingIsEmpty() throws {
        XCTAssertEqual(problem(try makeCopy(RingDatabase.inMemory()).path, keys: []), .empty)
    }

    /// Every copy that can be saved can be brought back: a day on which the ring counted no step, with its tags.
    func testACopyWithNothingButZerosStillOpens() throws {
        let phone = try RingDatabase.inMemory(), tags = ["day-tags.json": Data("{}".utf8)]
        try phone.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-16T09:00")!, value: 0)])
        let copy = try makeCopy(phone, files: tags)
        XCTAssertTrue(copy.hasReadings)
        let seen = try look(copy.path, keys: [])
        XCTAssertEqual([seen.firstDay.iso, seen.lastDay.iso, "\(seen.nights)"], ["2026-11-16", "2026-11-16", "0"])
        let empty = try RingDatabase.inMemory()
        XCTAssertEqual(try empty.importHistory(fromBackupAt: copy.path, now: WallMinute(iso: "2026-11-19T10:00")!,
                                               kind: HistoryImport.phoneBackupKind).files, tags)
    }

    /// Zeros before the first real reading don't make the history look longer.
    func testZerosDontCountBesideReadings() throws {
        let phone = try BackupSnapshotTests.makePhoneDatabase(at: root.appendingPathComponent("ring.db").path)
        try phone.upsertSeries(kind: "steps", rows: [SeriesPoint(ts: WallMinute(iso: "2026-10-01T09:00")!, value: 0)])
        XCTAssertEqual(try look(try makeCopy(phone).path, keys: []).firstDay.iso, "2026-11-17")
    }

    // MARK: - The search

    /// A folder with made-up files. `away`: those iCloud lists only by their stand-in; `never`: those that don't arrive.
    private final class Folder: PhoneBackupReading {
        struct Refused: Error {}
        var files: [String: Data] = [:]
        var away: Set<String> = []
        var never: Set<String> = []
        var unreadable: Set<String> = []
        private(set) var copied: [String] = []
        private(set) var asked: [String] = []

        func names() throws -> [String] { files.keys.map { away.contains($0) ? ".\($0).icloud" : $0 } + ["roshi-ring-backups.json"] }
        func download(_ name: String) -> Bool {
            asked.append(name)
            return !never.contains(name)
        }
        func start(of name: String, count: Int) throws -> Data {
            guard let data = files[name], !unreadable.contains(name) else { throw Refused() }
            return data.prefix(count)
        }
        func copyOut(_ name: String, toNewFileAt path: String) throws {
            guard let data = files[name], !unreadable.contains(name) else { throw Refused() }
            copied.append(name)
            try data.write(to: URL(fileURLWithPath: path))
        }
    }

    private func day(_ n: Int) -> String { String(format: "ring-phone-2026-11-%02d.db.gz", n) }

    /// A folder whose copies of the days 1 to `count` are all the same sound backup, locked with `key`.
    private func folder(_ count: Int) throws -> Folder {
        let locked = try Data(contentsOf: URL(fileURLWithPath: BackupLock.lockCopy(try makeCopy(), key: key, sealer: XORSealer()).path))
        let folder = Folder()
        for n in 1...count { folder.files[day(n)] = locked }
        return folder
    }

    private func search(_ folder: Folder, keys: [Data]) throws -> PhoneBackupSearch {
        let work = root.appendingPathComponent("phone-restore-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        return PhoneBackupSearch(folder: folder, work: work, keys: keys, sealer: XORSealer())
    }

    func testTheNewestCopyIsOpenedAndNoOther() throws {
        let folder = try folder(4)
        let found = try search(folder, keys: [key]).newest()
        XCTAssertEqual(found.opened?.backup.fileName, day(4))
        XCTAssertEqual(found.opened?.look.nights, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(found.opened?.path))), folder.files[day(4)])
        XCTAssertEqual(found.skipped, [])
        XCTAssertEqual(found.all.count, 4)
        XCTAssertEqual(folder.copied, [day(4)])
    }

    /// An older copy never comes without a word about the newer ones.
    func testNewerCopiesThatDontOpenAreNamed() throws {
        let folder = try folder(6), otherKey = BackupRecoveryCode.new().key
        folder.files[day(6)] = try BackupLock.lock(Data("x".utf8), key: otherKey, sealer: XORSealer())
        folder.files[day(5)]?[200] ^= 1
        folder.unreadable = [day(4)]
        folder.away = [day(3)]
        folder.never = [day(3)]
        let search = try search(folder, keys: [key])
        let found = try search.newest()
        XCTAssertEqual(found.opened?.backup.fileName, day(2))
        XCTAssertEqual(found.skipped.map(\.backup.fileName), [day(6), day(5), day(4), day(3)])
        XCTAssertEqual(found.skipped.map(\.problem), [.noKey(BackupLock.keyID(otherKey)), .damaged, .notRead, .notDownloaded])
        XCTAssertEqual(found.missingKeys, [BackupLock.keyID(otherKey)])
        // The copies that didn't open left nothing behind, and one can be opened by itself.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: search.work.path).count, 1)
        XCTAssertEqual(try search.open(found.all[5]).get().backup.fileName, day(1))
    }

    /// Without the key nothing is copied, only the first bytes are read: there can be hundreds of copies.
    func testWithoutTheKeyTheCodeIsAskedFor() throws {
        let folder = try folder(20)
        let found = try search(folder, keys: [BackupRecoveryCode.new().key]).newest()
        XCTAssertNil(found.opened)
        XCTAssertEqual(found.missingKeys, [BackupLock.keyID(key)])
        XCTAssertEqual(found.skipped.map(\.backup.fileName), (11...20).reversed().map(day))
        XCTAssertEqual(found.all.count, 20)
        XCTAssertEqual(folder.copied, [])
        let code = try XCTUnwrap(BackupRecoveryCode(key: key))
        let typed = try BackupRecoveryCode(typed: code.text.lowercased(), for: found.missingKeys)
        XCTAssertEqual(try search(folder, keys: [typed.key]).newest().opened?.backup.fileName, day(20))
    }

    func testOnlyAFewCopiesAreDownloaded() throws {
        let folder = try folder(9)
        folder.away = Set((3...9).map(day))
        folder.never = folder.away
        let found = try search(folder, keys: [key]).newest()
        XCTAssertEqual(folder.asked, (5...9).reversed().map(day))
        XCTAssertEqual(found.opened?.backup.fileName, day(2))
        XCTAssertEqual(found.skipped.count, 7)
    }

    func testAnEmptyFolder() throws {
        let found = try search(Folder(), keys: [key]).newest()
        XCTAssertEqual(found, PhoneBackupSearch.Found())
    }
}

final class PhoneBackupAdoptionTests: XCTestCase {
    private let today = RingDay(iso: "2026-11-19")!
    private let file = "ring-phone-2026-11-19.db.gz"
    private let aside = "ring-phone-2026-11-19.set-aside-1.db.gz"
    private var root: URL!
    private var folder: DirectoryFolder!
    private let key = BackupRecoveryCode.new().key

    override func setUpWithError() throws {
        root = try ImportFixtures.tempDirectory()
        let url = root.appendingPathComponent("Chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folder = DirectoryFolder(url)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() }
    private func bytes(_ name: String) throws -> Data { try Data(contentsOf: folder.url.appendingPathComponent(name)) }
    private func put(_ name: String, _ data: Data) throws { try data.write(to: folder.url.appendingPathComponent(name)) }
    private func marker() throws -> PhoneBackupFolder.MarkerRead { folder.readMarker(listed: try names()) }
    private func seen(_ marker: PhoneBackupFolder.MarkerRead? = nil) throws -> PhoneBackupAdoption.Seen {
        PhoneBackupAdoption.Seen(marker: try marker ?? self.marker(), listing: try folder.list())
    }
    /// The backup that the person looked into: the folder's file `name`, as it is now.
    private func opened(_ name: String? = nil) throws -> PhoneBackupAdoption.Opened {
        let name = name ?? file
        return .init(try XCTUnwrap(FoundBackup.all(in: [name]).first), digest: RingSHA256.hex(try bytes(name)))
    }
    /// The folder's number. `seen`: the folder when the person looked into it, `opened` what they looked into; as it is now when
    /// left out.
    private func adopt(_ seen: PhoneBackupAdoption.Seen? = nil, opened: PhoneBackupAdoption.Opened? = nil) throws -> Result<String, PhoneBackupProblem> {
        let before = try seen ?? PhoneBackupAdoption.Seen(marker: marker(), listing: (try? folder.list()) ?? [])
        return PhoneBackupAdoption.adopt(folder, seen: before, opened: try opened ?? self.opened(), owner: "new", today: today, newFolder: "made")
            .map(\.folder)
    }

    /// Back up now, with the steps of the app.
    private func backUp(_ phone: RingDatabase, owner: String, written: [WrittenCopy], day: RingDay? = nil) throws -> Result<PhoneBackupSaved, PhoneBackupProblem> {
        let work = root.appendingPathComponent("phone-backup-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        let plain = try phone.writeBackup(toPath: work.appendingPathComponent(file).path)
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: XORSealer())
        let comparison = PhoneBackupComparison(snapshotPath: plain.path, keys: [key], sealer: XORSealer(), filesHeld: { _, _ in true })
        return PhoneBackupSave.save(locked, day: day ?? today, into: folder, owner: owner, written: written, newFolder: "folder-1",
                                    comparison: comparison)
    }

    /// The whole way: a phone saves, Raavu is deleted, a new install restores and goes on in the same folder on the same day.
    /// The old install, if it is still there, stops. Its copy of today stays beside the new one, whatever is in it: the person
    /// may have that one's recovery code.
    func testANewInstallGoesOnInItsOldFolder() throws {
        let old = try RingDatabase(path: root.appendingPathComponent("old.db").path), from = WallMinute(iso: "2026-11-17T22:00")!
        try old.upsertSeries(kind: "hr", rows: (0..<40).map { SeriesPoint(ts: from.adding(minutes: 30 * $0)!, value: 58) })
        try old.upsertSleep([SleepSession(start: from, end: from.adding(minutes: 420)!, stages: [SleepStage(start: from, stage: "light", minutes: 420)])])
        try old.addRaw(syncedAt: WallMinute(iso: "2026-11-18T07:45")!, label: "hr", packets: [[0x15, 0x01]])
        let first = try backUp(old, owner: "old", written: []).get()

        // The new install knows nothing yet, and is refused.
        let new = try RingDatabase(path: root.appendingPathComponent("new.db").path)
        XCTAssertEqual(PhoneBackupSave.check(folder, owner: "new", written: [], day: today), .failure(.otherOwner))
        let mine = root.appendingPathComponent(file).path
        try folder.copyOut(file, toNewFileAt: mine)
        let opened = root.appendingPathComponent("opened.db.gz")
        try BackupLock.unlock(try bytes(file), key: key, sealer: XORSealer()).write(to: opened)
        _ = try new.importHistory(fromBackupAt: opened.path, now: WallMinute(iso: "2026-11-19T10:00")!, kind: HistoryImport.phoneBackupKind)

        let adopted = try PhoneBackupAdoption.adopt(folder, seen: seen(), opened: self.opened(), owner: "new", today: today, newFolder: "made").get()
        XCTAssertEqual(adopted.folder, "folder-1")
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), PhoneBackupFolder.markerData(owner: "new", folder: "folder-1"))
        XCTAssertEqual(try names(), [file, PhoneBackupFolder.markerName].sorted())

        // Without the record of the copy it opened, today's stays as it is.
        XCTAssertEqual(try backUp(new, owner: "new", written: []), .failure(.todayTaken))
        // `PhoneBackupState.recordingAdopted`
        XCTAssertEqual(adopted.todaysBytes, first.written.bytes)
        let record = WrittenCopy(folder: "folder-1", day: today.iso, bytes: try XCTUnwrap(adopted.todaysBytes), stays: true)
        let next = try backUp(new, owner: "new", written: [record]).get()
        XCTAssertEqual(next.setAsideName, aside)
        XCTAssertEqual(RingSHA256.hex(try bytes(aside)), first.written.fileSHA256)
        // From then on today's is this install's own.
        try new.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-19T11:00")!, value: 61)])
        XCTAssertTrue(try backUp(new, owner: "new", written: [next.written]).get().replacedOwnCopy)
        XCTAssertEqual(try names(), [aside, file, PhoneBackupFolder.markerName].sorted())

        XCTAssertEqual(PhoneBackupSave.check(folder, owner: "old", written: [first.written], day: today), .failure(.otherOwner))
    }

    /// The person brought back an older copy than today's. The new phone can save at once, and today's stays too.
    func testTodaysCopyIsNoHindranceWhenAnOlderOneWasBroughtBack() throws {
        let old = try BackupSnapshotTests.makePhoneDatabase(at: root.appendingPathComponent("old.db").path)
        let yesterdays = try backUp(old, owner: "old", written: [], day: today.adding(days: -1)).get()
        try old.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-19T07:00")!, value: 60)])
        let todays = try backUp(old, owner: "old", written: [yesterdays.written]).get()
        let adopted = try PhoneBackupAdoption.adopt(folder, seen: seen(), opened: opened("ring-phone-2026-11-18.db.gz"), owner: "new",
                                                    today: today, newFolder: "made").get()
        let new = try RingDatabase(path: root.appendingPathComponent("new.db").path)
        try new.upsertSeries(kind: "hr", rows: [SeriesPoint(ts: WallMinute(iso: "2026-11-19T09:00")!, value: 61)])
        let record = WrittenCopy(folder: adopted.folder, day: today.iso, bytes: try XCTUnwrap(adopted.todaysBytes), stays: true)
        XCTAssertEqual(try backUp(new, owner: "new", written: [record]).get().setAsideName, aside)
        XCTAssertEqual(RingSHA256.hex(try bytes(aside)), todays.written.fileSHA256)
    }

    /// Today's copy is only in iCloud: this install could save nothing today, so the other phone isn't stopped for it. Newer
    /// versions of iOS list such a file under its own name.
    func testAFolderWhoseCopyOfTodayIsStillInICloudIsNotTakenOver() throws {
        let theirs = PhoneBackupFolder.markerData(owner: "old", folder: "theirs"), yesterdays = "ring-phone-2026-11-18.db.gz"
        try put(PhoneBackupFolder.markerName, theirs)
        try put(yesterdays, Data("yesterday's".utf8))
        let looked = try opened(yesterdays)
        try put("." + file + ".icloud", Data())
        XCTAssertEqual(try adopt(opened: looked), .failure(.notReadable))
        try FileManager.default.moveItem(at: folder.url.appendingPathComponent("." + file + ".icloud"), to: folder.url.appendingPathComponent(file))
        folder.onlyInTheCloud = [file]
        XCTAssertEqual(try adopt(opened: looked), .failure(.notReadable))
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), theirs)
        XCTAssertEqual(folder.changes, [])
        // An earlier one is no hindrance.
        try put(".ring-phone-2026-11-17.db.gz.icloud", Data())
        folder.onlyInTheCloud = []
        XCTAssertEqual(try adopt(opened: looked), .success("theirs"))
    }

    /// Right before "Yes, bring it back" counts: a newer backup, or another one under the name of the one that was opened, makes
    /// the dates on the screen old. A download that ends, an older backup that shows up, or a file that isn't a backup doesn't.
    func testTheLastLookBeforeTheHistoryComesBack() throws {
        typealias A = PhoneBackupAdoption
        let old = Data("a copy".utf8), waiting = ".ring-phone-2026-11-20.db.gz.icloud", newer = "ring-phone-2026-11-20.db.gz"
        try put(file, old)
        try put(waiting, Data())
        let seen = try self.seen(), opened = try self.opened()
        func now(_ since: A.Seen, chosen: Bool = false) -> A.Seen? { A.lookAgain(folder, since: since, opened: opened, chosen: chosen) }
        XCTAssertEqual(now(seen), seen)
        // The person was told that the newer one isn't here yet.
        try FileManager.default.moveItem(at: folder.url.appendingPathComponent(waiting), to: folder.url.appendingPathComponent(newer))
        try put("notes.txt", old)
        try put(".ring-phone-2026-11-17.db.gz.icloud", Data())
        try put("ring-phone-2026-11-18.db.gz", old)
        let later = try XCTUnwrap(now(seen))
        XCTAssertEqual(later, try self.seen())
        // Saved again since. Who chose an older one knew that there are newer ones.
        try put(newer, Data("a longer copy".utf8))
        XCTAssertNil(now(later))
        XCTAssertEqual(now(later, chosen: true), try self.seen())
        try put("ring-phone-2026-11-21.db.gz", old)
        XCTAssertNil(now(try self.seen(), chosen: false).flatMap { _ in now(later) })
        XCTAssertNotNil(now(later, chosen: true))

        // A marker that arrives now is taken as it is; one that changed is left for `adopt` to refuse.
        let theirs = PhoneBackupFolder.markerData(owner: "old", folder: "theirs")
        let without = try self.seen()
        try put(PhoneBackupFolder.markerName, theirs)
        XCTAssertEqual(now(without)?.marker, .absent)
        XCTAssertEqual(now(try self.seen(.notDownloaded))?.marker, .bytes(theirs))

        // Another file under the name of the one that was opened.
        try put(file, Data("b copy".utf8))
        for chosen in [false, true] { XCTAssertNil(now(without, chosen: chosen)) }
        folder.onlyInTheCloud = [file]
        XCTAssertNotNil(now(without), "nothing is downloaded for this; `adopt` refuses it")
        // The folder is gone: what was opened is a private copy.
        try FileManager.default.removeItem(at: folder.url)
        XCTAssertEqual(now(seen), seen)
    }

    /// Between "Yes, bring it back" and now, another phone took the folder over, or it got a marker, or lost it.
    func testOnlyTheFolderThatWasLookedIntoIsTakenOver() throws {
        try put(file, Data("a copy".utf8))
        let without = try seen(), another = PhoneBackupFolder.markerData(owner: "another", folder: "theirs")
        let old = try seen(.bytes(PhoneBackupFolder.markerData(owner: "old", folder: "theirs")))
        XCTAssertEqual(try adopt(old), .failure(.otherOwner))
        try put(PhoneBackupFolder.markerName, another)
        XCTAssertEqual(try adopt(old), .failure(.otherOwner))
        XCTAssertEqual(try adopt(without), .failure(.otherOwner))
        // It couldn't be read then.
        XCTAssertEqual(try adopt(seen(.notDownloaded)), .failure(.notReadable))
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), another)
        XCTAssertEqual(folder.changes, [])
        XCTAssertEqual(try adopt(seen(.bytes(another))), .success("theirs"))
    }

    /// The marker is the same, but another phone has just saved there: it isn't the one that stopped.
    func testAFolderInWhichABackupWasSavedMeanwhileIsNotTakenOver() throws {
        let theirs = PhoneBackupFolder.markerData(owner: "old", folder: "theirs"), yesterdays = "ring-phone-2026-11-18.db.gz"
        try put(PhoneBackupFolder.markerName, theirs)
        try put(yesterdays, Data("yesterday's".utf8))
        let before = try seen(), looked = try opened(yesterdays)
        try put(file, Data("a copy".utf8))
        XCTAssertEqual(try adopt(before, opened: looked), .failure(.otherOwner), "a new one")
        let after = try seen()
        XCTAssertEqual(try adopt(after, opened: looked).map { _ in "" }, .success(""))
        try put(PhoneBackupFolder.markerName, theirs)
        try put(file, Data("a longer copy".utf8))
        XCTAssertEqual(try adopt(after, opened: looked), .failure(.otherOwner), "one that was there, saved again")

        // The opened one itself: another file, then only in iCloud, then gone.
        let now = try seen(), same = try opened()
        try put(file, Data("b longer copy".utf8))
        XCTAssertEqual(try adopt(now, opened: same), .failure(.otherOwner))
        folder.onlyInTheCloud = [file]
        XCTAssertEqual(try adopt(now, opened: same), .failure(.notReadable))
        folder.onlyInTheCloud = []
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(file))
        XCTAssertEqual(try adopt(now, opened: same), .failure(.notReadable))
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), theirs)
    }

    func testCopiesWithoutAMarkerGetOne() throws {
        try put(file, Data("a copy".utf8))
        XCTAssertEqual(try adopt(), .success("made"))
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), PhoneBackupFolder.markerData(owner: "new", folder: "made"))
        XCTAssertEqual(try bytes(file), Data("a copy".utf8))
    }

    func testItsOwnFolderStaysAsItIs() throws {
        try put(file, Data("a copy".utf8))
        try put(PhoneBackupFolder.markerName, PhoneBackupFolder.markerData(owner: "new", folder: "mine"))
        XCTAssertEqual(try adopt(), .success("mine"))
        XCTAssertEqual(folder.changes, [])
    }

    func testWhatIsRefusedStaysAsItIs() throws {
        let marker = PhoneBackupFolder.markerData(owner: "old", folder: "theirs")
        try put(PhoneBackupFolder.markerName, marker)
        try put(file, Data("a copy".utf8))
        folder.markerOverride = .notDownloaded
        XCTAssertEqual(try adopt(), .failure(.notReadable))
        // Another phone changed the marker after it was read.
        folder.markerOverride = .bytes(PhoneBackupFolder.markerData(owner: "older", folder: "theirs"))
        XCTAssertEqual(try adopt(), .failure(.notSaved))
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), marker)
        folder.markerOverride = .bytes(Data("{\"schema\":2}".utf8))
        XCTAssertEqual(try adopt(), .failure(.otherOwner))
        folder.markerOverride = nil
        folder.unreachable = true
        XCTAssertEqual(try adopt(), .failure(.noAccess))
        folder.unreachable = false
        try put("ring-2026-11-18.db.gz", Data("the Mac's".utf8))
        XCTAssertEqual(try adopt(), .failure(.macFolder))
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), marker)
        XCTAssertEqual(try bytes(file), Data("a copy".utf8))
    }
}
