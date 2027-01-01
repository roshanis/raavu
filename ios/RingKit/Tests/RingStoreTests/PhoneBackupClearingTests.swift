// RingStoreTests: clearing out this install's own old backups (promise D10). The phone, its history and the folder are
// made up; the sealer is a stand-in, so this runs on Linux too.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class PhoneBackupClearingTests: XCTestCase {
    private let key = Data((0..<32).map { UInt8($0) })
    private let tags = "day-tags.json"
    private let first = RingDay(iso: "2026-10-05")!   // a Monday
    private var root: URL!
    private var folderURL: URL!
    private var folder: DirectoryFolder!
    private var phone: RingDatabase!
    private var written: [WrittenCopy] = []
    private var cleared = PhoneBackupClearing.Cleared()
    /// The copy from before the last one, for whose sake others went.
    private var keeper: WrittenCopy?
    /// Runs between the save and the clearing out: another writer in the folder.
    private var beforeClearing: (() throws -> Void)?

    override func setUpWithError() throws {
        root = try ImportFixtures.tempDirectory()
        folderURL = root.appendingPathComponent("Chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        folder = DirectoryFolder(folderURL)
        phone = try RingDatabase(path: root.appendingPathComponent("phone.db").path)
        written = []
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: - The phone

    private func day(_ n: Int) -> RingDay { first.adding(days: n)! }
    private func file(_ n: Int) -> String { "ring-phone-\(day(n).iso).db.gz" }

    private func live(_ phone: RingDatabase, _ n: Int, value: Double = 58) throws {
        try phone.upsertSeries(kind: "hr", rows: (0..<4).map { SeriesPoint(ts: day(n).midnight.adding(minutes: 360 * $0)!, value: value) })
    }

    /// Day `n` with the steps of the app: the snapshot, the lock, the save, the clearing.
    @discardableResult
    private func backUp(_ n: Int, _ phone: RingDatabase? = nil, files: [String: Data] = [:], damage: String = "", key: Data? = nil,
                        keys: [Data]? = nil, keep: PhoneBackupKeep = .standard, clears: Bool = true) throws -> PhoneBackupSaved {
        let key = key ?? self.key
        let work = root.appendingPathComponent("phone-backup-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: work) }
        let plain = try (phone ?? self.phone).writeBackup(toPath: work.appendingPathComponent(file(n)).path, files: files)
        let locked = try BackupLock.lockCopy(plain, key: key, sealer: XORSealer())
        func filesHeld(_ earlier: [String: Data], _ new: [String: Data]) -> Bool { Set(earlier.keys).isSubset(of: new.keys) }
        let comparison = PhoneBackupComparison(snapshotPath: plain.path, keys: keys ?? [key], sealer: XORSealer(), filesHeld: filesHeld)
        keeper = written.last   // `PhoneBackupState.lastCopy`
        let saved = try PhoneBackupSave.save(locked, day: day(n), into: folder, owner: "me", written: written, newFolder: "folder-1",
                                             damage: damage, comparison: comparison).get()
        try beforeClearing?()
        written.removeAll { $0.folder == saved.written.folder && $0.day == saved.written.day }
        written.append(saved.written)
        cleared = .init()
        if clears, let keeper {
            cleared = PhoneBackupClearing.run(in: folder, keeper: keeper, owner: "me", written: written, today: day(n), work: work,
                                              keys: keys ?? [key], sealer: XORSealer(), filesHeld: filesHeld, keep: keep)
        }
        // As `PhoneBackupState.recordingCleared`.
        written.removeAll(where: cleared.removed.contains)
        for i in written.indices where cleared.staying.contains(written[i]) { written[i].stays = true }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: work.path)), [file(n), file(n) + ".locked"])
        return saved
    }

    private func names() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folderURL.path)).subtracting([PhoneBackupFolder.markerName])
    }

    private func put(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: folderURL.appendingPathComponent(name)) }

    /// The readings that a restore of the folder's file `name` brings to an empty phone.
    private func restored(_ name: String) throws -> Int {
        let plain = root.appendingPathComponent(UUID().uuidString + ".db.gz")
        try BackupLock.unlock(try Data(contentsOf: folderURL.appendingPathComponent(name)), key: key, sealer: XORSealer()).write(to: plain)
        let empty = try RingDatabase.inMemory()
        return try XCTUnwrap(empty.importHistory(fromBackupAt: plain.path, now: day(200).midnight, kind: HistoryImport.phoneBackupKind)
            .tables["samples"]).added
    }

    // MARK: - Which copies keep their place

    /// A backup every day for 72 days: after each one the newest 7 are there and one for each of the last 8 weeks before
    /// them, and the week's copy is the one from its last day.
    func test_D10_theNewestSevenAndOneAWeekStay() throws {
        for n in 0..<72 {
            try live(phone, n)
            try backUp(n)
            let there = try names()
            for back in 0..<7 where n - back >= 0 { XCTAssertTrue(there.contains(file(n - back)), "day \(n), \(back) back") }
            XCTAssertLessThanOrEqual(there.count, 15)
            XCTAssertEqual(there, Set(written.map { "ring-phone-\($0.day).db.gz" }))
        }
        // Day 71 is a Tuesday. The newest 7 begin on day 65, a Wednesday, so the week before that ends on Sunday, day 62.
        let days = Array(65...71), sundays = [13, 20, 27, 34, 41, 48, 55, 62]
        XCTAssertEqual(try names(), Set((days + sundays).map(file)))
        XCTAssertTrue(folder.changes.contains("remove \(file(0))"))
        XCTAssertEqual(try restored(file(71)), 72 * 4)
        XCTAssertEqual(try restored(file(13)), 14 * 4)
    }

    private func past(_ days: [Int], keep: PhoneBackupKeep = .standard, today: Int = 300) -> [Int] {
        let copies = days.map { WrittenCopy(folder: "f", day: day($0).iso, bytes: 5, contentSHA256: "c", fileSHA256: "d") }
        let listing = days.map { ListedBackup(name: file($0), bytes: 5) }
        return PhoneBackupRetention.pastTheirPlace(listing: listing, written: copies.shuffled(), folder: "f", today: day(today), keep: keep)
            .map { RingDay(iso: $0.day)!.days(since: first) }
    }

    /// It goes by copies, not by the calendar: a break of months takes nothing away.
    func test_D10_timeAloneTakesNoCopyAway() {
        XCTAssertEqual(past([0, 30, 60, 90, 120, 150, 180, 299]), [])
        XCTAssertEqual(past(Array(0..<7), today: 300), [])
        // Once a month: 7 newest, 8 weeks, and only then the oldest goes.
        XCTAssertEqual(past((0..<17).map { $0 * 17 }), [0, 17])
        XCTAssertEqual(past(Array(0..<10), keep: PhoneBackupKeep(newest: 7, weeks: 0)), [0, 1, 2])
        // Never the newest one, whatever the numbers say.
        XCTAssertEqual(past([1, 2, 3], keep: PhoneBackupKeep(newest: 0, weeks: 0)), [1, 2])
        XCTAssertEqual(past([]), [])
    }

    func testOnlyCopiesOfThisInstallThatAreThereCount() {
        let days = Array(0..<10)
        var copies = days.map { WrittenCopy(folder: "f", day: day($0).iso, bytes: 5, contentSHA256: "c", fileSHA256: "d") }
        var listing = days.map { ListedBackup(name: file($0), bytes: 5) }
        func past() -> [String] {
            PhoneBackupRetention.pastTheirPlace(listing: listing, written: copies, folder: "f", today: day(20), keep: PhoneBackupKeep(newest: 7, weeks: 0))
                .map(\.day)
        }
        XCTAssertEqual(past(), [0, 1, 2].map { day($0).iso })
        // The person deleted three newer ones: the rest move up, and nothing goes.
        listing.removeAll { [file(7), file(8), file(9)].contains($0.name) }
        XCTAssertEqual(past(), [])
        listing = days.map { ListedBackup(name: file($0), bytes: 5) }
        // Another size, another folder number, only a stand-in, no record of what is in it: not one of these.
        listing[0] = ListedBackup(name: file(0), bytes: 6)
        copies[1].folder = "other"
        listing[2] = ListedBackup(name: "." + file(2) + ".icloud", bytes: nil)
        XCTAssertEqual(past(), [])
        copies[3].contentSHA256 = nil
        XCTAssertEqual(past(), [])
        // Saved while the clock was a year ahead: it takes no place from the others and isn't touched.
        copies = days.map { WrittenCopy(folder: "f", day: day($0).iso, bytes: 5, contentSHA256: "c", fileSHA256: "d") }
        listing = days.map { ListedBackup(name: file($0), bytes: 5) }
        for n in 365..<375 {
            copies.append(WrittenCopy(folder: "f", day: day(n).iso, bytes: 5, contentSHA256: "c", fileSHA256: "d"))
            listing.append(ListedBackup(name: file(n), bytes: 5))
        }
        XCTAssertEqual(past(), [0, 1, 2].map { day($0).iso })
    }

    // MARK: - What is never removed

    /// Files of the same kind that this install didn't write, or can't prove it did, stay, whatever their name says.
    func test_D10_onlyFilesThisInstallCanProveItWroteGo() throws {
        let keep = PhoneBackupKeep(newest: 1, weeks: 0)
        for n in 0..<4 {
            try live(phone, n)
            try backUp(n, clears: false)
        }
        // The first one was changed since, with the same size. The second is this phone's.
        var bytes = try Data(contentsOf: folderURL.appendingPathComponent(file(0)))
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: folderURL.appendingPathComponent(file(0)))
        let others = ["ring-phone-2026-01-01.db.gz", "ring-phone-2026-01-02.db", "ring-phone-2026-10-05.set-aside-1.db.gz",
                      ".ring-phone-2026-01-03.db.gz.tmp", ".ring-phone-2026-01-04.db.gz.icloud", "holiday.jpg"]
        for name in others { try put(name, name) }
        try live(phone, 4)
        try backUp(4, keep: keep)
        XCTAssertEqual(try names(), Set(others + [0, 3, 4].map(file)))
        XCTAssertEqual(cleared.removed.map(\.day), [day(1).iso, day(2).iso])
        XCTAssertEqual(cleared.staying.map(\.day), [day(0).iso])
        for name in others { XCTAssertEqual(try Data(contentsOf: folderURL.appendingPathComponent(name)), Data(name.utf8)) }
        // The marker stays as well.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(PhoneBackupFolder.markerName).path))
        XCTAssertEqual(folder.changes.filter { $0.hasPrefix("remove ") }, ["remove \(file(1))", "remove \(file(2))"])
    }

    /// The history was lost and partly synced again: the copies with the whole of it stay for good.
    func test_D10_aCopyWithSomethingTheNewerOneLacksStays() throws {
        let keep = PhoneBackupKeep(newest: 1, weeks: 0)
        for n in 0..<3 {
            try live(phone, n)
            try backUp(n, clears: false)
        }
        let after = try RingDatabase(path: root.appendingPathComponent("after.db").path)
        for n in 2..<4 { try live(after, n) }
        try backUp(3, after, clears: false)
        try live(after, 4)
        try backUp(4, after, keep: keep)
        XCTAssertEqual(cleared.removed, [])
        XCTAssertEqual(cleared.staying.count, 3)
        XCTAssertEqual(try names(), Set((0...4).map(file)))
        // They aren't looked into again, also when the newest copy has everything.
        for n in 0..<6 { try live(after, n) }
        let looks = folder.copiesOut
        try backUp(5, after, keep: keep)
        XCTAssertEqual(folder.copiesOut, looks + 2)
        XCTAssertEqual(try names(), Set([0, 1, 2, 4, 5].map(file)))
        XCTAssertEqual(try restored(file(2)), 12)
    }

    /// The copy just saved has everything, but it is only on this phone yet. The one before it, which may have left the phone,
    /// lacks a day, so the old copies with that day stay.
    func test_D10_nothingGoesForTheSakeOfTheCopyJustSaved() throws {
        for n in 0..<3 {
            try live(phone, n)
            try backUp(n, clears: false)
        }
        let partly = try RingDatabase(path: root.appendingPathComponent("partly.db").path)
        try live(partly, 3)
        try backUp(3, partly, clears: false)
        try live(phone, 3)
        try live(phone, 4)
        try backUp(4, keep: PhoneBackupKeep(newest: 1, weeks: 0))
        XCTAssertEqual(cleared.removed, [])
        XCTAssertEqual(try names(), Set((0...4).map(file)))
    }

    /// The same for what the app's own files hold, and for damage they had seen.
    func test_D10_aCopyWithFilesTheNewerOneLacksStays() throws {
        let keep = PhoneBackupKeep(newest: 1, weeks: 0)
        let days: [(files: [String: Data], damage: String, there: [Int])] = [
            ([tags: Data("a".utf8)], "", [0]), ([:], "", [0, 1]), ([:], "7f", [0, 1, 2]), ([:], "7f", [0, 1, 2, 3]), ([:], "7f", [0, 1, 3, 4]),
        ]
        for (n, day) in days.enumerated() {
            try live(phone, n)
            try backUp(n, files: day.files, damage: day.damage, keep: keep)
            XCTAssertEqual(try names(), Set(day.there.map(file)), "\(n)")
        }
    }

    func test_D10_aCopyWithAnotherKeyStays() throws {
        let keep = PhoneBackupKeep(newest: 1, weeks: 0), newKey = Data((0..<32).map { UInt8(200 - $0) })
        // Also with both keys at hand: somebody may have kept the recovery code of the first one.
        for keys in [[newKey], [newKey, key]] {
            try tearDownWithError()
            try setUpWithError()
            for n in 0..<4 {
                try live(phone, n)
                try backUp(n, key: n == 0 ? key : newKey, keys: n == 0 ? [key] : keys, keep: keep)
            }
            XCTAssertEqual(try names(), Set([0, 2, 3].map(file)))
            XCTAssertEqual(written.filter { $0.stays == true }.map(\.day), [day(0).iso])
        }
    }

    func test_D10_copiesFromBeforeARestoreStay() throws {
        for n in 0..<3 {
            try live(phone, n)
            try backUp(n, clears: false)
        }
        // `PhoneBackupState.recordingRestore`
        for i in written.indices { written[i].stays = true }
        for n in 3..<6 {
            try live(phone, n)
            try backUp(n, keep: PhoneBackupKeep(newest: 1, weeks: 0))
        }
        XCTAssertEqual(try names(), Set([0, 1, 2, 4, 5].map(file)))
    }

    /// Another writer changes the file between the look into it and the removal.
    func test_D10_aFileChangedInTheMeantimeStays() throws {
        for n in 0..<2 {
            try live(phone, n)
            try backUp(n)
        }
        try live(phone, 2)
        folder.beforeRemove = { try self.put(self.file(0), "something else") }
        try backUp(2, keep: PhoneBackupKeep(newest: 1, weeks: 0))
        XCTAssertEqual(cleared.staying.map(\.day), [day(0).iso])
        XCTAssertEqual(try Data(contentsOf: folderURL.appendingPathComponent(file(0))), Data("something else".utf8))
    }

    /// The newer copy is the reason why an old one can go. When another writer changes or removes it, at the latest right
    /// before the removal, nothing goes.
    func test_D10_nothingGoesWhenTheNewerCopyIsNoLongerTheOneThatWasSaved() throws {
        let keep = PhoneBackupKeep(newest: 1, weeks: 0), newer = folderURL.appendingPathComponent(file(3))
        for n in 0..<4 {
            try live(phone, n)
            try backUp(n, clears: false)
        }
        try live(phone, 4)
        let before = written, bytes = try Data(contentsOf: newer)
        func again() throws {
            written = before
            try bytes.write(to: newer)
            try? FileManager.default.removeItem(at: folderURL.appendingPathComponent(file(4)))
            try backUp(4, keep: keep)
        }
        let changes: [() throws -> Void] = [{ try self.put(self.file(3), "another phone's") }, { try FileManager.default.removeItem(at: newer) }]
        for change in changes {
            for late in [false, true] {
                if late { folder.beforeRemove = change } else { beforeClearing = change }
                try again()
                XCTAssertEqual(cleared, .init())
                XCTAssertTrue(try names().isSuperset(of: [0, 1, 2].map(file)))
                folder.beforeRemove = nil; beforeClearing = nil
            }
        }
        // And what stays is tried again: none of them is marked as one that stays for good.
        try again()
        XCTAssertEqual(try names(), Set([3, 4].map(file)))
    }

    /// Another phone took the folder over in the meantime, or its marker can't be read now.
    func test_D10_nothingGoesInAFolderThatIsNoLongerThisInstalls() throws {
        for n in 0..<2 {
            try live(phone, n)
            try backUp(n)
        }
        let markers: [PhoneBackupFolder.MarkerRead] = [
            .bytes(PhoneBackupFolder.markerData(owner: "another", folder: "folder-1")), .notDownloaded, .absent,
            .bytes(PhoneBackupFolder.markerData(owner: "me", folder: "folder-2")),
        ]
        for (i, marker) in markers.enumerated() {
            try live(phone, i + 2)
            beforeClearing = { self.folder.markerOverride = marker }
            try backUp(i + 2, keep: PhoneBackupKeep(newest: 1, weeks: 0))
            XCTAssertEqual(cleared, .init(), "\(marker)")
            folder.markerOverride = nil
        }
        XCTAssertEqual(try names(), Set((0...markers.count + 1).map(file)))
    }

    /// A failure on the way takes nothing with it and is tried again after the next backup.
    func testWhatCantBeDoneNowIsLeftForTheNextTime() throws {
        let keep = PhoneBackupKeep(newest: 1, weeks: 0)
        for n in 0..<2 {
            try live(phone, n)
            try backUp(n)
        }
        let problems: [(DirectoryFolder) -> Void] = [
            { $0.onlyInTheCloud = [self.file(0)] }, { $0.onlyInTheCloud = Set((1..<9).map(self.file)) },
            { $0.refusesCopyOut = true }, { $0.beforeRemove = { throw DirectoryFolder.Refused() } },
        ]
        for (i, problem) in problems.enumerated() {
            problem(folder)
            try live(phone, i + 2)
            try backUp(i + 2, keep: keep)
            XCTAssertTrue(try names().contains(file(0)), "\(i)")
            XCTAssertFalse(cleared.staying.contains { $0.day == day(0).iso }, "\(i)")
            folder.onlyInTheCloud = []; folder.refusesCopyOut = false; folder.beforeRemove = nil
        }
        try live(phone, 9)
        try backUp(9, keep: keep)
        XCTAssertFalse(try names().contains(file(0)))
        // Nothing private is left from all this.
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix("phone-backup-") })
    }

    /// A folder with many old copies is cleared out over several backups, and nothing new since the last one is no hindrance.
    func testAFewAtATimeAndAlsoAfterAnUnchangedBackup() throws {
        for n in 0..<9 {
            try live(phone, n)
            try backUp(n, clears: false)
        }
        let keep = PhoneBackupKeep(newest: 1, weeks: 0)
        XCTAssertTrue(try backUp(9, keep: keep).skippedUnchanged)
        XCTAssertEqual(cleared.removed.map(\.day), [0, 1, 2].map { day($0).iso })
        XCTAssertTrue(try backUp(9, keep: keep).skippedUnchanged)
        try backUp(9, keep: keep)
        XCTAssertEqual(try names(), [file(8)])
        // The one that is left is the one with everything.
        XCTAssertEqual(try restored(file(8)), 36)
    }

    /// Android's folder says neither where a file is nor how to remove one: nothing is cleared out there.
    func testAFolderWithoutTheseCallsIsNeverClearedOut() throws {
        final class Plain: PhoneBackupFolderAccess {
            func list() throws -> [ListedBackup] { [] }
            func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead { .absent }
            func create(_ name: String, contents: Data) throws {}
            func copy(localFile path: String, to name: String) throws {}
            func rename(_ from: String, to: String) throws {}
            func replace(_ name: String, with from: String, expecting digest: String) throws {}
            func size(of name: String) throws -> Int64 { 0 }
            func digest(of name: String) throws -> String { "" }
        }
        XCTAssertFalse(Plain().isOnThisPhone("a"))
        XCTAssertThrowsError(try Plain().remove("a", expecting: "", while: "b", has: ""))
        XCTAssertThrowsError(try Plain().copyOut("a", toNewFileAt: "/nowhere"))
    }
}
