// RingStoreTests: putting a phone backup into the chosen folder. The folder is a temporary directory
// behind a stand-in for the app's coordinated file access, which records every change it makes.
// Synthetic files only.
import Foundation
import XCTest
import RingTime
@testable import RingStore

/// The chosen folder as a plain directory. Like the app's folder access, every call does what it says or
/// throws and changes nothing.
final class DirectoryFolder: PhoneBackupFolderAccess {
    struct Refused: Error {}

    let url: URL
    /// Every change, in order: "create NAME", "copy NAME", "rename FROM TO", "replace NAME FROM",
    /// "remove NAME".
    private(set) var changes: [String] = []
    /// When set, a copy writes only this many bytes under its name, then fails (a cut-off write).
    var cutOffCopyAfter: Int?
    /// When set, the marker read gives this instead of reading the file.
    var markerOverride: PhoneBackupFolder.MarkerRead?
    /// When true, the folder cannot be listed.
    var unreachable = false

    init(_ url: URL) { self.url = url }

    private func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

    func list() throws -> [ListedBackup] {
        if unreachable { throw Refused() }
        return try FileManager.default.contentsOfDirectory(atPath: url.path).sorted().map { name in
            let size = (try? FileManager.default.attributesOfItem(atPath: file(name).path)[.size] as? NSNumber)?.int64Value
            return ListedBackup(name: name, bytes: name.hasSuffix(".icloud") ? nil : size)
        }
    }

    func readMarker(listed: [String]) -> PhoneBackupFolder.MarkerRead {
        if let markerOverride { return markerOverride }
        if listed.contains(PhoneBackupFolder.markerName), let data = try? Data(contentsOf: file(PhoneBackupFolder.markerName)) {
            return .bytes(data)
        }
        return listed.contains(PhoneBackupFolder.markerPlaceholderName) ? .notDownloaded : .absent
    }

    func create(_ name: String, contents: Data) throws {
        guard !exists(name) else { throw Refused() }
        try contents.write(to: file(name))
        changes.append("create \(name)")
    }

    func copy(localFile path: String, to name: String) throws {
        guard !exists(name) else { throw Refused() }
        if let cut = cutOffCopyAfter {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
            try bytes.prefix(cut).write(to: file(name))
            changes.append("copy \(name) (cut off)")
            throw Refused()
        }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: file(name))
        if damageCopiedBytes {
            var data = try Data(contentsOf: file(name))
            data[data.count - 1] ^= 1
            try data.write(to: file(name))
        }
        changes.append("copy \(name)")
        try duringCopy?()
    }

    func rename(_ from: String, to: String) throws {
        guard exists(from), !exists(to) else { throw Refused() }
        try FileManager.default.moveItem(at: file(from), to: file(to))
        changes.append("rename \(from) \(to)")
    }

    func replace(_ name: String, with from: String, expecting digest: String) throws {
        guard exists(name), exists(from) else { throw Refused() }
        guard try PhoneBackupSave.fileDigest(at: file(name)) == digest else { throw PhoneBackupFileChanged() }
        // A stand-in for the app's atomic swap; only this test folder's own files are involved.
        let parked = file(".parked-" + UUID().uuidString)
        try FileManager.default.moveItem(at: file(name), to: parked)
        try FileManager.default.moveItem(at: file(from), to: file(name))
        try FileManager.default.removeItem(at: parked)
        changes.append("replace \(name) \(from)")
    }

    var damageCopiedBytes = false
    /// Runs while the new copy is being written, after the save's first look at today's file: another
    /// writer changing the folder in the middle of a save.
    var duringCopy: (() throws -> Void)?
    var failReadBack = false

    func digest(of name: String) throws -> String {
        guard !failReadBack else { throw Refused() }
        return try PhoneBackupSave.fileDigest(at: file(name))
    }

    /// When true, the folder's files can't be copied out (a full disk, a file that is still in iCloud).
    var refusesCopyOut = false
    /// How often a file was copied out to be looked into.
    private(set) var copiesOut = 0

    func copyOut(_ name: String, toNewFileAt path: String) throws {
        guard !refusesCopyOut else { throw Refused() }
        copiesOut += 1
        try FileManager.default.copyItem(at: file(name), to: URL(fileURLWithPath: path))
    }

    /// Files whose bytes aren't on the phone.
    var onlyInTheCloud: Set<String> = []
    /// Runs between the clearing's look into a file and its removal.
    var beforeRemove: (() throws -> Void)?

    func isOnThisPhone(_ name: String) -> Bool { exists(name) && !onlyInTheCloud.contains(name) }

    func remove(_ name: String, expecting digest: String, while keeper: String, has keeperDigest: String) throws {
        try beforeRemove?()
        guard exists(name) else { throw Refused() }
        guard (try? PhoneBackupSave.fileDigest(at: file(keeper))) == keeperDigest else { throw PhoneBackupKeeperChanged() }
        guard try PhoneBackupSave.fileDigest(at: file(name)) == digest else { throw PhoneBackupFileChanged() }
        try FileManager.default.removeItem(at: file(name))
        changes.append("remove \(name)")
    }

    func size(of name: String) throws -> Int64 {
        guard let n = try FileManager.default.attributesOfItem(atPath: file(name).path)[.size] as? NSNumber else {
            throw Refused()
        }
        return n.int64Value
    }
}

final class PhoneBackupSaveTests: XCTestCase {
    private var root: URL!
    private var folderURL: URL!
    private var folder: DirectoryFolder!
    private var snapshot: PhoneBackupCopy!
    private let me = "owner-me"
    private let today = RingDay(iso: "2026-11-19")!

    override func setUpWithError() throws {
        root = try ImportFixtures.tempDirectory()
        folderURL = root.appendingPathComponent("Chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        folder = DirectoryFolder(folderURL)
        let db = try BackupSnapshotTests.makePhoneDatabase(at: root.appendingPathComponent("ring.db").path)
        snapshot = try db.writeBackup(toPath: root.appendingPathComponent("ring-phone-2026-11-19.db.gz").path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func put(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: folderURL.appendingPathComponent(name))
    }

    private func bytes(_ name: String) throws -> Data { try Data(contentsOf: folderURL.appendingPathComponent(name)) }

    private func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: folderURL.path)) }

    /// Every file in the folder with its bytes.
    private func contents() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for name in try names() { out[name] = try bytes(name) }
        return out
    }

    private func save(written: [WrittenCopy] = [], day: RingDay? = nil, newFolder: String = "folder-new",
                      skipIfUnchanged: Bool = true)
        -> Result<PhoneBackupSaved, PhoneBackupProblem> {
        PhoneBackupSave.save(snapshot, day: day ?? today, into: folder, owner: me, written: written,
                             newFolder: newFolder, skipIfUnchanged: skipIfUnchanged)
    }

    private func adoptAsMine(folderNumber: String = "folder-1") throws {
        try Data(PhoneBackupFolder.markerData(owner: me, folder: folderNumber))
            .write(to: folderURL.appendingPathComponent(PhoneBackupFolder.markerName))
    }

    // MARK: - Writing

    func testEmptyFolderGetsTheMarkerThenTheCopy() throws {
        let saved = try save().get()
        XCTAssertEqual(saved, PhoneBackupSaved(
            written: WrittenCopy(folder: "folder-new", day: "2026-11-19", bytes: snapshot.bytes,
                                 contentSHA256: snapshot.contentSHA256, fileSHA256: snapshot.sha256, damage: ""),
            wroteMarker: true, replacedOwnCopy: false, skippedUnchanged: false))
        XCTAssertEqual(folder.changes, [
            "create .roshi-ring-backups.json.tmp",
            "rename .roshi-ring-backups.json.tmp roshi-ring-backups.json",
            "copy .ring-phone-2026-11-19.db.gz.tmp",
            "rename .ring-phone-2026-11-19.db.gz.tmp ring-phone-2026-11-19.db.gz",
        ])
        XCTAssertEqual(try names(), ["roshi-ring-backups.json", "ring-phone-2026-11-19.db.gz"])
        XCTAssertEqual(try bytes("roshi-ring-backups.json"), PhoneBackupFolder.markerData(owner: me, folder: "folder-new"))
        XCTAssertEqual(try bytes("ring-phone-2026-11-19.db.gz"), try Data(contentsOf: URL(fileURLWithPath: snapshot.path)))
        XCTAssertEqual(try RingSHA256.hex(fileAtPath: folderURL.appendingPathComponent("ring-phone-2026-11-19.db.gz").path),
                       snapshot.sha256)
    }

    func testAFolderWithItsOwnMarkerKeepsItsNumber() throws {
        try adoptAsMine(folderNumber: "folder-1")
        let saved = try save(newFolder: "folder-unused").get()
        XCTAssertEqual(saved.written.folder, "folder-1")
        XCTAssertFalse(saved.wroteMarker)
        XCTAssertEqual(try bytes("roshi-ring-backups.json"), PhoneBackupFolder.markerData(owner: me, folder: "folder-1"))
        XCTAssertEqual(folder.changes, ["copy .ring-phone-2026-11-19.db.gz.tmp",
                                        "rename .ring-phone-2026-11-19.db.gz.tmp ring-phone-2026-11-19.db.gz"])
    }

    /// The backup's real name is only ever made by renaming a whole, size-checked temporary copy.
    func testTheRealNameIsOnlyEverMadeFromTheTemporaryCopy() throws {
        try adoptAsMine()
        let earlier = try save().get()
        let first = try save(written: [earlier.written], skipIfUnchanged: false).get()
        XCTAssertTrue(first.replacedOwnCopy)
        for change in folder.changes {
            let parts = change.split(separator: " ").map(String.init)
            switch parts[0] {
            case "copy", "create":
                XCTAssertTrue(parts[1].hasPrefix(".") && parts[1].hasSuffix(".tmp"), change)
            case "rename":
                XCTAssertTrue(parts[1].hasSuffix(".tmp"), change)
            case "replace":
                XCTAssertEqual(parts[1], "ring-phone-2026-11-19.db.gz", change)
                XCTAssertEqual(parts[2], ".ring-phone-2026-11-19.db.gz.tmp", change)
            default:
                XCTFail(change)
            }
        }
        XCTAssertEqual(try names(), ["roshi-ring-backups.json", "ring-phone-2026-11-19.db.gz"])
    }

    func testACutOffCopyLeavesOnlyTheTemporaryName() throws {
        try adoptAsMine()
        folder.cutOffCopyAfter = 100
        XCTAssertEqual(save(), .failure(.notSaved))
        XCTAssertFalse(try names().contains("ring-phone-2026-11-19.db.gz"))
        XCTAssertEqual(try bytes(".ring-phone-2026-11-19.db.gz.tmp").count, 100)
        XCTAssertEqual(folder.changes, ["copy .ring-phone-2026-11-19.db.gz.tmp (cut off)"])
    }

    /// A leftover copy under today's temporary name (here a cut-off one) never blocks a later try the same
    /// day: that try takes the next free temporary name. The leftover is never removed or changed.
    func testALeftoverCopyTempDoesNotBlockTheSameDay() throws {
        try adoptAsMine()
        folder.cutOffCopyAfter = 100
        XCTAssertEqual(save(), .failure(.notSaved))
        let leftover = try bytes(".ring-phone-2026-11-19.db.gz.tmp")
        folder.cutOffCopyAfter = nil
        let saved = try save().get()
        XCTAssertEqual(saved.written, WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: snapshot.bytes,
                                                  contentSHA256: snapshot.contentSHA256, fileSHA256: snapshot.sha256, damage: ""))
        XCTAssertEqual(folder.changes, ["copy .ring-phone-2026-11-19.db.gz.tmp (cut off)",
                                        "copy .ring-phone-2026-11-19.1.db.gz.tmp",
                                        "rename .ring-phone-2026-11-19.1.db.gz.tmp ring-phone-2026-11-19.db.gz"])
        XCTAssertEqual(try bytes(".ring-phone-2026-11-19.db.gz.tmp"), leftover)
        XCTAssertEqual(try bytes("ring-phone-2026-11-19.db.gz"), try Data(contentsOf: URL(fileURLWithPath: snapshot.path)))
        XCTAssertEqual(try names(), [PhoneBackupFolder.markerName, ".ring-phone-2026-11-19.db.gz.tmp",
                                     "ring-phone-2026-11-19.db.gz"])
        // The next day writes under its own first temporary name; the leftover still stays as it was.
        let next = try save(day: RingDay(iso: "2026-11-20")!).get()
        XCTAssertEqual(next.written.day, "2026-11-20")
        XCTAssertEqual(Array(folder.changes.suffix(2)), ["copy .ring-phone-2026-11-20.db.gz.tmp",
                                                         "rename .ring-phone-2026-11-20.db.gz.tmp ring-phone-2026-11-20.db.gz"])
        XCTAssertEqual(try bytes(".ring-phone-2026-11-19.db.gz.tmp"), leftover)
    }

    func testACopyWhoseSizeDiffersIsNeverPutInPlace() throws {
        try adoptAsMine()
        let short = PhoneBackupCopy(path: snapshot.path, bytes: snapshot.bytes + 1, sha256: snapshot.sha256)
        XCTAssertEqual(PhoneBackupSave.save(short, day: today, into: folder, owner: me, written: [], newFolder: "x"),
                       .failure(.notSaved))
        XCTAssertFalse(try names().contains("ring-phone-2026-11-19.db.gz"))
        // The copy left under the temporary name does not block the next try that day.
        let leftover = try bytes(".ring-phone-2026-11-19.db.gz.tmp")
        XCTAssertEqual(try save().get().written.day, "2026-11-19")
        XCTAssertEqual(folder.changes.last, "rename .ring-phone-2026-11-19.1.db.gz.tmp ring-phone-2026-11-19.db.gz")
        XCTAssertEqual(try bytes(".ring-phone-2026-11-19.db.gz.tmp"), leftover)
    }

    /// A leftover marker under its temporary name (the marker's create worked, then the rename did not, or
    /// the app was stopped in between) never blocks the folder: the next try writes the marker under the next
    /// free temporary name, then the copy. The leftover is never removed or changed.
    func testALeftoverMarkerTempDoesNotBlockTheFolder() throws {
        try put(".roshi-ring-backups.json.tmp", "a marker that was cut off")
        let saved = try save().get()
        XCTAssertTrue(saved.wroteMarker)
        XCTAssertEqual(saved.written.folder, "folder-new")
        XCTAssertEqual(folder.changes, [
            "create .roshi-ring-backups.1.json.tmp",
            "rename .roshi-ring-backups.1.json.tmp roshi-ring-backups.json",
            "copy .ring-phone-2026-11-19.db.gz.tmp",
            "rename .ring-phone-2026-11-19.db.gz.tmp ring-phone-2026-11-19.db.gz",
        ])
        XCTAssertEqual(try bytes(".roshi-ring-backups.json.tmp"), Data("a marker that was cut off".utf8))
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), PhoneBackupFolder.markerData(owner: me, folder: "folder-new"))
        XCTAssertEqual(try names(), [".roshi-ring-backups.json.tmp", PhoneBackupFolder.markerName, "ring-phone-2026-11-19.db.gz"])
    }

    /// A temporary name listed only as an iCloud stand-in is taken too: the next name is used.
    func testATemporaryNameStillInICloudIsTaken() throws {
        try put("..roshi-ring-backups.json.tmp.icloud", "stand-in")
        try put("..ring-phone-2026-11-19.db.gz.tmp.icloud", "stand-in")
        _ = try save().get()
        XCTAssertEqual(folder.changes, [
            "create .roshi-ring-backups.1.json.tmp",
            "rename .roshi-ring-backups.1.json.tmp roshi-ring-backups.json",
            "copy .ring-phone-2026-11-19.1.db.gz.tmp",
            "rename .ring-phone-2026-11-19.1.db.gz.tmp ring-phone-2026-11-19.db.gz",
        ])
    }

    /// Past the last temporary name of a sequence the try ends with "not saved" and writes nothing at all.
    func testPastTheLastTemporaryNameNothingIsWritten() throws {
        let copyTemps = PhoneBackupName(day: today).tempNames
        // A folder with its marker, every temporary name of today's copy taken.
        try adoptAsMine()
        for name in copyTemps { try put(name, "left over") }
        var before = try contents()
        XCTAssertEqual(save(), .failure(.notSaved))
        XCTAssertEqual(try contents(), before)
        // A folder without a marker, every temporary name of today's copy taken: not even the marker.
        try FileManager.default.removeItem(at: folderURL.appendingPathComponent(PhoneBackupFolder.markerName))
        before = try contents()
        XCTAssertEqual(save(), .failure(.notSaved))
        XCTAssertEqual(try contents(), before)
        // A folder without a marker, every temporary name of the marker taken: neither marker nor copy.
        for name in copyTemps { try FileManager.default.removeItem(at: folderURL.appendingPathComponent(name)) }
        for name in PhoneBackupFolder.markerTempNames { try put(name, "left over") }
        before = try contents()
        XCTAssertEqual(save(), .failure(.notSaved))
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(folder.changes, [])
        // A folder that has its marker needs no marker name, so it still gets its copy.
        try adoptAsMine()
        XCTAssertEqual(try save().get().written.folder, "folder-1")
        XCTAssertEqual(folder.changes, ["copy .ring-phone-2026-11-19.db.gz.tmp",
                                        "rename .ring-phone-2026-11-19.db.gz.tmp ring-phone-2026-11-19.db.gz"])
    }

    // MARK: - Today's file

    /// Promise D3 (docs/PROMISES.md): a backup that fails part way never replaces the last good copy, and
    /// leaves every other file in the folder as it was.
    func test_D3_aFailedBackupNeverReplacesTheLastGoodCopy() throws {
        try adoptAsMine()
        try put("ring-phone-2026-11-18.db.gz", "yesterday's good copy")
        try put("ring-phone-2026-11-19.db.gz", "an earlier good copy of today")
        let mine = WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 29)
        let before = try contents()
        for cut in [0, 1, 10, 100] {
            folder.cutOffCopyAfter = cut
            XCTAssertEqual(save(written: [mine], skipIfUnchanged: false), .failure(.notSaved), "cut at \(cut)")
            for (name, data) in before { XCTAssertEqual(try bytes(name), data, "\(name), cut at \(cut)") }
        }
    }

    func test_D3_sameLengthDamageAndReadErrorsProtectTheLastGoodCopy() throws {
        let first = try save().get()
        let file = PhoneBackupName(day: today).fileName
        let good = try bytes(file)
        folder.damageCopiedBytes = true
        XCTAssertEqual(save(written: [first.written], skipIfUnchanged: false), .failure(.notSaved))
        folder.damageCopiedBytes = false
        folder.failReadBack = true
        XCTAssertEqual(save(written: [first.written]), .failure(.notSaved))
        XCTAssertEqual(try bytes(file), good)
        XCTAssertFalse(folder.changes.contains { $0.hasPrefix("replace ") })
    }

    func test_D3_damagedOrUnverifiedCopyCannotSuppressRepair() throws {
        let first = try save().get()
        let file = PhoneBackupName(day: today).fileName
        let good = try bytes(file)
        var damaged = good
        damaged[0] ^= 1
        try damaged.write(to: folderURL.appendingPathComponent(file))
        let repaired = try save(written: [first.written]).get()
        XCTAssertFalse(repaired.skippedUnchanged)
        XCTAssertEqual(try bytes(file), good)
        // The damaged file is kept beside it, not thrown away.
        XCTAssertEqual(try bytes(try XCTUnwrap(repaired.setAsideName)), damaged)
        XCTAssertTrue(try save(written: [repaired.written]).get().skippedUnchanged)
        var legacy = first.written
        legacy.fileSHA256 = nil
        XCTAssertFalse(try save(written: [legacy]).get().skippedUnchanged)
    }

    #if canImport(CryptoKit)
    func test_D3_checkBeforeSealingAndCompareAgainstThePreviousCiphertext() throws {
        let key = AESGCMBackupSealer.newKey()
        let plain = try XCTUnwrap(snapshot)
        let url = URL(fileURLWithPath: plain.path)
        let original = try Data(contentsOf: url)
        var damaged = original
        damaged[0] ^= 1
        try damaged.write(to: url)
        XCTAssertThrowsError(try BackupLock.lockCopy(plain, key: key, sealer: AESGCMBackupSealer()))
        try original.write(to: url)
        snapshot = try BackupLock.lockCopy(plain, key: key, sealer: AESGCMBackupSealer())
        let saved = try save().get()
        try FileManager.default.removeItem(atPath: snapshot.path)
        snapshot = try BackupLock.lockCopy(plain, key: key, sealer: AESGCMBackupSealer())
        XCTAssertNotEqual(saved.written.fileSHA256, snapshot.sha256)
        XCTAssertTrue(try save(written: [saved.written]).get().skippedUnchanged)
        folder.damageCopiedBytes = true
        XCTAssertEqual(save(written: [saved.written], skipIfUnchanged: false), .failure(.notSaved))
        let locked = try bytes(PhoneBackupName(day: today).fileName)
        XCTAssertEqual(try BackupLock.unlock(locked, key: key, sealer: AESGCMBackupSealer()), original)
    }
    #endif

    func testOwnCopyOfTodayIsReplaced() throws {
        try adoptAsMine()
        try put("ring-phone-2026-11-19.db.gz", "an earlier copy of today")
        let mine = WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 24, contentSHA256: "c",
                               fileSHA256: try folder.digest(of: "ring-phone-2026-11-19.db.gz"))
        let saved = try save(written: [mine]).get()
        XCTAssertTrue(saved.replacedOwnCopy)
        XCTAssertNil(saved.setAsideName)
        XCTAssertEqual(try bytes("ring-phone-2026-11-19.db.gz"), try Data(contentsOf: URL(fileURLWithPath: snapshot.path)))
        XCTAssertEqual(folder.changes, ["copy .ring-phone-2026-11-19.db.gz.tmp",
                                        "replace ring-phone-2026-11-19.db.gz .ring-phone-2026-11-19.db.gz.tmp"])
    }

    /// The app's tags were in today's first copy and were damaged after it: that copy stays, once, and is restored whole.
    func test_D3_todaysCopyFromBeforeTheAppsFilesWereDamagedIsKept() throws {
        let db = try BackupSnapshotTests.makePhoneDatabase(at: root.appendingPathComponent("files.db").path)
        var written: [WrittenCopy] = []
        func backUp(_ tags: String, damage: String) throws -> PhoneBackupSaved {
            let path = root.appendingPathComponent("\(UUID().uuidString).db.gz").path
            let copy = try db.writeBackup(toPath: path, files: ["day-tags.json": Data(tags.utf8)])
            let saved = try PhoneBackupSave.save(copy, day: today, into: folder, owner: me, written: written, newFolder: "folder-1",
                                                 damage: damage).get()
            written.append(saved.written)
            return saved
        }
        let file = PhoneBackupName(day: today).fileName
        XCTAssertEqual(try backUp("good", damage: "").written.damage, "")
        let good = try bytes(file)
        XCTAssertEqual(try backUp("{broken", damage: "a").setAsideName, "ring-phone-2026-11-19.set-aside-1.db.gz")
        XCTAssertEqual(try bytes("ring-phone-2026-11-19.set-aside-1.db.gz"), good)
        // The next ones of the day take each other's place as before.
        let next = try backUp("a new list", damage: "a")
        XCTAssertTrue(next.replacedOwnCopy)
        XCTAssertNil(next.setAsideName)
        XCTAssertEqual(try bytes("ring-phone-2026-11-19.set-aside-1.db.gz"), good)
        // Damaged a second time, which gives another mark: the new list is kept too, next to the first copy.
        let list = try bytes(file)
        XCTAssertEqual(try backUp("{broken", damage: "7").setAsideName, "ring-phone-2026-11-19.set-aside-2.db.gz")
        XCTAssertEqual(try bytes("ring-phone-2026-11-19.set-aside-2.db.gz"), list)
        XCTAssertEqual(try bytes("ring-phone-2026-11-19.set-aside-1.db.gz"), good)
        // A copy from before 0.7.1 holds none of these files.
        written = written.map { WrittenCopy(folder: $0.folder, day: $0.day, bytes: $0.bytes, contentSHA256: $0.contentSHA256, fileSHA256: $0.fileSHA256) }
        XCTAssertTrue(try backUp("one more", damage: "c").replacedOwnCopy)
    }

    func test_D3_aDifferentFileOfTheSameNameAndSizeIsKeptNotReplaced() throws {
        try adoptAsMine()
        let file = "ring-phone-2026-11-19.db.gz"
        // This install wrote today's copy and recorded its digest.
        try put(file, "an earlier copy of today")
        let digest = try folder.digest(of: file)
        let mine = WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 24, contentSHA256: "c", fileSHA256: digest)
        // Something else put a different file there: same name, same 24 bytes.
        try put(file, "someone else's same size")
        let saved = try save(written: [mine]).get()
        XCTAssertFalse(saved.replacedOwnCopy)
        XCTAssertEqual(saved.setAsideName, "ring-phone-2026-11-19.set-aside-1.db.gz")
        // The other file is whole under the set-aside name, and today's name holds the fresh copy.
        XCTAssertEqual(try bytes("ring-phone-2026-11-19.set-aside-1.db.gz"), Data("someone else's same size".utf8))
        XCTAssertEqual(try bytes(file), try Data(contentsOf: URL(fileURLWithPath: snapshot.path)))
        XCTAssertFalse(folder.changes.contains { $0.hasPrefix("replace ") })
        // A set-aside file is not a backup name: never listed as one, never this install's copy.
        XCTAssertEqual(PhoneBackupName.backups(in: Array(try names())).map(\.fileName), [file])
    }

    /// Codex review of PR 160, case 1: today's file is this install's verified copy when the save
    /// starts, and another writer puts different bytes there while the new copy is being written.
    func test_D3_aFileThatChangesDuringTheSaveIsKeptNotReplaced() throws {
        try adoptAsMine()
        let file = "ring-phone-2026-11-19.db.gz"
        try put(file, "original")
        let mine = WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 8, contentSHA256: "c",
                               fileSHA256: try folder.digest(of: file))
        folder.duringCopy = { [self] in try put(file, "external") }
        let saved = try save(written: [mine]).get()
        XCTAssertFalse(saved.replacedOwnCopy)
        let aside = try XCTUnwrap(saved.setAsideName)
        XCTAssertEqual(try bytes(aside), Data("external".utf8))
        XCTAssertEqual(try bytes(file), try Data(contentsOf: URL(fileURLWithPath: snapshot.path)))
        XCTAssertFalse(folder.changes.contains { $0.hasPrefix("replace ") })
    }

    /// The same change during the save with every set-aside name taken: the changed file stays where it is.
    func test_D3_aFileThatChangesDuringTheSaveStaysWhenNoSetAsideNameIsFree() throws {
        try adoptAsMine()
        let file = "ring-phone-2026-11-19.db.gz"
        try put(file, "original")
        let mine = WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 8, contentSHA256: "c",
                               fileSHA256: try folder.digest(of: file))
        for name in PhoneBackupName(day: today).setAsideNames { try put(name, "kept earlier") }
        folder.duringCopy = { [self] in try put(file, "external") }
        XCTAssertEqual(save(written: [mine]), .failure(.todayTaken))
        XCTAssertEqual(try bytes(file), Data("external".utf8))
        for name in PhoneBackupName(day: today).setAsideNames { XCTAssertEqual(try bytes(name), Data("kept earlier".utf8)) }
    }

    /// Codex review of PR 160, case 2: a record made before digests were kept is not proof. A file of
    /// the same name and size is kept, whether it is this install's old copy or something else.
    func test_D3_aRecordWithoutADigestNeverAuthorizesAReplacement() throws {
        try adoptAsMine()
        let file = "ring-phone-2026-11-19.db.gz"
        try put(file, "an earlier copy of today")
        for digest in [nil, ""] as [String?] {
            try put(file, "someone else's same size")
            let mine = WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 24, contentSHA256: "c", fileSHA256: digest)
            let saved = try save(written: [mine], skipIfUnchanged: false).get()
            XCTAssertFalse(saved.replacedOwnCopy)
            XCTAssertEqual(try bytes(try XCTUnwrap(saved.setAsideName)), Data("someone else's same size".utf8))
            XCTAssertEqual(try bytes(file), try Data(contentsOf: URL(fileURLWithPath: snapshot.path)))
        }
        XCTAssertFalse(folder.changes.contains { $0.hasPrefix("replace ") })
    }

    func test_D3_anUnreadableFileOfTodayIsLeftAlone() throws {
        try adoptAsMine()
        let file = "ring-phone-2026-11-19.db.gz"
        try put(file, "an earlier copy of today")
        let mine = WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 24, contentSHA256: "c",
                               fileSHA256: try folder.digest(of: file))
        let before = try contents()
        folder.failReadBack = true
        XCTAssertEqual(save(written: [mine]), .failure(.notSaved))
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(folder.changes, [])
    }

    func test_D3_withEverySetAsideNameTakenNothingIsWritten() throws {
        try adoptAsMine()
        let file = "ring-phone-2026-11-19.db.gz"
        try put(file, "an earlier copy of today")
        let mine = WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 24, contentSHA256: "c",
                               fileSHA256: try folder.digest(of: file))
        try put(file, "someone else's same size")
        for name in PhoneBackupName(day: today).setAsideNames { try put(name, "kept earlier") }
        let before = try contents()
        XCTAssertEqual(save(written: [mine]), .failure(.todayTaken))
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(folder.changes, [])
    }

    func testAnotherInstallsFileForTodayIsLeftAlone() throws {
        try adoptAsMine()
        try put("ring-phone-2026-11-19.db.gz", "another install's copy")
        let before = try contents()
        // Not in `written`, written under another folder number, or with another size: never this install's.
        for written in [[], [WrittenCopy(folder: "folder-2", day: "2026-11-19", bytes: 22)],
                        [WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: 23)]] {
            XCTAssertEqual(save(written: written), .failure(.todayTaken))
        }
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(folder.changes, [])
    }

    func testAStandInForTodayIsLeftAlone() throws {
        try adoptAsMine()
        try put(".ring-phone-2026-11-19.db.gz.icloud", "stand-in")
        let before = try contents()
        XCTAssertEqual(save(written: [WrittenCopy(folder: "folder-1", day: "2026-11-19", bytes: snapshot.bytes)]),
                       .failure(.todayTaken))
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(folder.changes, [])
    }

    // MARK: - Folders that are not used

    func testTheMacsFolderGetsNothing() throws {
        for name in ["ring-2026-11-18.db", "today.json"] {
            try FileManager.default.removeItem(at: folderURL)
            try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
            try put(name, "the Mac's file")
            let before = try contents()
            XCTAssertEqual(save(), .failure(.macFolder), name)
            XCTAssertEqual(try contents(), before, name)
        }
        XCTAssertEqual(folder.changes, [])
    }

    func testAnotherInstallsFolderGetsNothing() throws {
        // Its marker.
        try Data(PhoneBackupFolder.markerData(owner: "owner-other", folder: "folder-9"))
            .write(to: folderURL.appendingPathComponent(PhoneBackupFolder.markerName))
        try put("ring-phone-2026-11-18.db", "another phone's copy")
        var before = try contents()
        XCTAssertEqual(save(), .failure(.otherOwner))
        XCTAssertEqual(try contents(), before)
        // Phone backups without a marker.
        try FileManager.default.removeItem(at: folderURL.appendingPathComponent(PhoneBackupFolder.markerName))
        before = try contents()
        XCTAssertEqual(save(), .failure(.otherOwner))
        XCTAssertEqual(try contents(), before)
        // A marker that is not this app's.
        try put(PhoneBackupFolder.markerName, "{}")
        before = try contents()
        XCTAssertEqual(save(), .failure(.otherOwner))
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(folder.changes, [])
    }

    func testAMarkerStillInICloudGetsNothing() throws {
        try put(PhoneBackupFolder.markerPlaceholderName, "stand-in")
        try put("ring-phone-2026-11-18.db", "a copy")
        let before = try contents()
        XCTAssertEqual(save(), .failure(.notReadable))
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(folder.changes, [])
    }

    func testAFolderThatCannotBeListedIsNoAccess() {
        folder.unreachable = true
        XCTAssertEqual(save(), .failure(.noAccess))
        XCTAssertEqual(PhoneBackupSave.check(folder, owner: me, written: [], day: today).map(\.folder), .failure(.noAccess))
        XCTAssertEqual(folder.changes, [])
    }

    // MARK: - Nothing is removed

    func testNothingInTheFolderIsEverRemovedOrChanged() throws {
        try adoptAsMine()
        let others = ["photo.jpg": "a photo", "notes.txt": "notes", "ring-phone-2026-11-01.db": "an older copy",
                      ".ring-phone-2026-11-02.db.icloud": "stand-in", ".ring-phone-2026-11-03.db.tmp": "a cut-off copy"]
        for (name, text) in others { try put(name, text) }
        let marker = try bytes(PhoneBackupFolder.markerName)
        var written: [WrittenCopy] = []
        for iso in ["2026-11-17", "2026-11-18", "2026-11-19", "2026-11-19"] {
            let saved = try save(written: written, day: RingDay(iso: iso)!, skipIfUnchanged: false).get()
            written.append(saved.written)
        }
        for (name, text) in others { XCTAssertEqual(try bytes(name), Data(text.utf8), name) }
        XCTAssertEqual(try bytes(PhoneBackupFolder.markerName), marker)
        XCTAssertEqual(try names(), Set(others.keys).union([PhoneBackupFolder.markerName, "ring-phone-2026-11-17.db.gz",
                                                             "ring-phone-2026-11-18.db.gz", "ring-phone-2026-11-19.db.gz"]))
        XCTAssertEqual(folder.changes.filter { $0.hasPrefix("replace") },
                       ["replace ring-phone-2026-11-19.db.gz .ring-phone-2026-11-19.db.gz.tmp"])
    }

    // MARK: - The check before a snapshot

    func testTheCheckWritesNothing() throws {
        XCTAssertEqual(PhoneBackupSave.check(folder, owner: me, written: [], day: today).map(\.replacesOwnCopy),
                       .success(false))
        XCTAssertEqual(try names(), [])
        try put("today.json", "{}")
        XCTAssertEqual(PhoneBackupSave.check(folder, owner: me, written: [], day: today).map(\.folder), .failure(.macFolder))
        XCTAssertEqual(folder.changes, [])
    }

    func testPlanNeedsAnOwnerAndAFolderNumber() {
        XCTAssertEqual(PhoneBackupSave.plan(listing: [], marker: .absent, owner: "", written: [], day: today,
                                            newFolder: "f").map(\.folder), .failure(.notSaved))
        XCTAssertEqual(PhoneBackupSave.plan(listing: [], marker: .absent, owner: me, written: [], day: today,
                                            newFolder: "").map(\.folder), .failure(.notSaved))
    }

    func testOnlyAReadyFolderIsKeptWhenChosen() {
        XCTAssertTrue(PhoneBackupProblem.todayTaken.keepsChosenFolder)
        XCTAssertTrue(PhoneBackupProblem.notSaved.keepsChosenFolder)
        for problem: PhoneBackupProblem in [.noAccess, .notReadable, .macFolder, .otherOwner] {
            XCTAssertFalse(problem.keepsChosenFolder, "\(problem)")
        }
    }
}
