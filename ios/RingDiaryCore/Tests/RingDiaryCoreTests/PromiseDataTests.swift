// RingDiaryCoreTests: the data promises D4, D5 and D7 (docs/PROMISES.md) in the app's own rules: the old
// copy of a moved file stays until a good new one is there; only the app's own leftover temporary copies are
// ever removed; a locked backup without its key says "nothing was changed". Made-up bytes and names only.
import Foundation
import XCTest
@testable import RingDiaryCore

final class PromiseDataTests: XCTestCase {
    func test_D4_afterAWriteTheOldCopyGoesOnlyWhenTheFileReadsBackGood() throws {
        let good = Data("good".utf8)
        let isGood: (Data) -> Bool = { $0 == good }
        XCTAssertTrue(CacheMove.mayRemoveAfterWrite(readBack: good, isGood: isGood))
        XCTAssertFalse(CacheMove.mayRemoveAfterWrite(readBack: nil, isGood: isGood))
        XCTAssertFalse(CacheMove.mayRemoveAfterWrite(readBack: Data(), isGood: isGood))
        XCTAssertFalse(CacheMove.mayRemoveAfterWrite(readBack: Data("goo".utf8), isGood: isGood))
        // A file over the read limit was written but reads back as nothing: the old copy stays.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("d4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = dir.appendingPathComponent("today.json")
        try Data(repeating: 0x20, count: CappedRead.limit + 1).write(to: big)
        XCTAssertFalse(CacheMove.mayRemoveAfterWrite(readBack: CappedRead.data(big), isGood: { _ in true }))
    }

    func test_D4_theOldCopyGoesOnlyWhenTheNewOneReadsBackGood() {
        let good = Data("good".utf8), bad = Data("bad".utf8), empty = Data()
        let isGood: (Data) -> Bool = { $0 == good }
        let choices: [Data?] = [nil, good, bad, empty]
        for old in choices {
            for current in choices {
                let move = CacheMove.decide(old: old, current: current, isGood: isGood)
                switch move {
                case .nothing:
                    XCTAssertNil(old)
                case .removeOld:
                    // The old copy goes without being written only when the file already holds a good one.
                    XCTAssertEqual(current, good, "old \(String(describing: old))")
                case .writeOldThenRemove:
                    XCTAssertEqual(old, good)
                    XCTAssertNotEqual(current, good)
                case .dropOld:
                    // Only an old copy that is not good itself is dropped, and only when no good copy exists.
                    XCTAssertNotNil(old)
                    XCTAssertNotEqual(old, good)
                    XCTAssertNotEqual(current, good)
                }
                // A good old copy is never lost while the file is not good.
                if old == good && current != good { XCTAssertEqual(move, .writeOldThenRemove) }
            }
        }
    }

    /// The first steps experiment turns a list of 0.7.0 into the newer form.
    func test_D4_theOldExperimentsStayUntilTheNewListReadsBack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("d4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent(ExperimentFile.name)
        var log = ExperimentLog()
        log.start(.tag(.alcohol), today: "2026-12-01")
        try ExperimentFile.save(log, to: file, was: .none)
        let old = try Data(contentsOf: file)
        log.start(.steps, today: "2026-12-20")
        let new = ExperimentFile.encode(log), was = ExperimentFile.read(file)
        // The same list, marked as one that 0.7.0 would read and save without its steps.
        let asOld = Data(String(decoding: new, as: UTF8.self).replacingOccurrences(of: "\"schema\":2", with: "\"schema\":1").utf8)
        XCTAssertEqual(ExperimentFile.decode(asOld), log)
        for back in [nil, Data(), new.prefix(new.count - 1), old, asOld] as [Data?] {
            XCTAssertThrowsError(try ExperimentFile.save(log, to: file, was: was, reading: { _ in
                guard let back else { throw CocoaError(.fileReadNoSuchFile) }
                return back
            })) {
                XCTAssertEqual($0 as? ExperimentFile.SaveError, .notReadBack)
            }
            XCTAssertEqual(try Data(contentsOf: file), old)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [ExperimentFile.name], "nothing half-written is left")
        }
        try ExperimentFile.save(log, to: file, was: was)
        XCTAssertEqual(ExperimentFile.read(file), .log(log))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [ExperimentFile.name])
    }

    /// A list that was written beside the old one when the app was stopped goes, and only that.
    func test_D5_aListThatNeverTookTheOldOnesPlaceIsRemoved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("d5-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = ["experiments.json", "experiments.json.damaged", "experiments.json.new", "day-tags.json"]
        for name in names { try Data(name.utf8).write(to: dir.appendingPathComponent(name)) }
        ExperimentFile.removeStaged(beside: dir.appendingPathComponent(ExperimentFile.name))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), Set(names).subtracting(["experiments.json.new"]))
    }

    func test_D5_onlyTheAppsOwnLeftoverCopiesAreEverRemoved() {
        let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        let prefixes = ["phone-backup-", "mac-import-"]
        let names = [
            "phone-backup-\(id)", "mac-import-\(id)",                       // the app's own: removed
            "phone-backup-", "phone-backup-\(id).db", "phone-backup-notanid", // not whole ids: kept
            "Ring report", "ring.db", id, "x-phone-backup-\(id)", "mac-import-\(id.lowercased())x",
        ]
        XCTAssertEqual(Set(TempCopies.leftovers(in: names, prefixes: prefixes)),
                       ["phone-backup-\(id)", "mac-import-\(id)"])
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: [""]), [])
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: []), [])
    }

    func test_D7_aRefusedRestoreSaysNothingWasChanged() {
        for text in [PhoneBackupRestoreWording.noKey, PhoneBackupRestoreWording.damaged,
                     PhoneBackupRestoreWording.notABackup, PhoneBackupRestoreWording.restoreFailed] {
            XCTAssertTrue(text.lowercased().contains("nothing was changed"), text)
        }
        // Without the key, the page that asks for the recovery code is where the refusal shows.
        XCTAssertTrue(RestoreWording.code.contains("so nothing was changed"))
        // Beside an older copy that opens, the line about the newer ones that were refused.
        for problem in RestoreWording.Problem.allCases {
            XCTAssertTrue(RestoreWording.newerFailed(2, newest: "2026-12-29", problem).hasSuffix("Nothing was changed."))
        }
        XCTAssertTrue(PhoneBackupRestoreWording.confirmMessage.contains("Nothing already on this phone is overwritten or deleted"))
        XCTAssertTrue(RestoreWording.yoursNote.contains("Nothing already on this phone is overwritten or deleted"))
    }

    /// D5 (part 4): a restore's unlocked or unzipped copy left by an app stopped midway is picked at launch.
    func test_D5_aRestoresLeftoverCopiesArePickedAtLaunch() {
        let id = "0F8FAD5B-D9CB-469F-A165-70867728950E"
        let names = ["phone-restore-\(id)", "ring-import-gz-\(id)", "phone-restore-notanid", "ring-import-gz-",
                     "photo-restore-\(id)", "Ring report"]
        XCTAssertEqual(TempCopies.leftovers(in: names, prefixes: TempCopies.restorePrefixes),
                       ["phone-restore-\(id)", "ring-import-gz-\(id)"])
        XCTAssertEqual(TempCopies.restorePrefixes, ["phone-restore-", "ring-import-gz-"])
    }
}
