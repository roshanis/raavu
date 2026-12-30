// RingStoreTests: the names of the phone's own backups, and which copy is this install's own.
// Names and sizes only; synthetic values.
import Foundation
import XCTest
import RingTime
@testable import RingStore

final class PhoneBackupNameTests: XCTestCase {
    private func day(_ iso: String) -> RingDay { RingDay(iso: iso)! }

    func testOnlyThePhonePatternIsABackup() throws {
        let file = try XCTUnwrap(PhoneBackupName("ring-phone-2026-11-19.db"))
        XCTAssertEqual(file.day, day("2026-11-19"))
        XCTAssertFalse(file.isCloudPlaceholder)
        XCTAssertEqual(file.fileName, "ring-phone-2026-11-19.db")
        let standIn = try XCTUnwrap(PhoneBackupName(".ring-phone-2026-11-19.db.icloud"))
        XCTAssertTrue(standIn.isCloudPlaceholder)
        XCTAssertEqual(standIn.fileName, "ring-phone-2026-11-19.db")
        for name in [".ring-phone-2026-11-19.db.tmp", "ring-2026-11-19.db", "ring-phone-2026-02-30.db",
                     "ring-phone-2026-13-01.db", "folder/ring-phone-2026-11-19.db", "ring-phone-2026-11-19.db.bak",
                     "xring-phone-2026-11-19.db", "ring-phone-2026-11-19.DB", "ring-phone-26-11-19.db",
                     "ring-phone-2026-11-1x.db", "roshi-ring-backups.json", "today.json", "", ".icloud"] {
            XCTAssertNil(PhoneBackupName(name), name)
        }
    }

    func testMacAndPhoneNamesNeverMatchEachOther() {
        XCTAssertFalse(MacBackupName.matches("ring-phone-2026-11-19.db"))
        XCTAssertFalse(MacBackupName.matches(".ring-phone-2026-11-19.db.icloud"))
        XCTAssertNil(PhoneBackupName("ring-2026-11-19.db"))
        XCTAssertNil(PhoneBackupName(".ring-2026-11-19.db.icloud"))
    }

    func testTheNamesItWrites() {
        let name = PhoneBackupName(day: day("2026-01-05"))
        XCTAssertTrue(name.isCompressed)
        XCTAssertEqual(name.listedName, "ring-phone-2026-01-05.db.gz")
        XCTAssertEqual(name.fileName, "ring-phone-2026-01-05.db.gz")
        XCTAssertEqual(name.tempName, ".ring-phone-2026-01-05.db.gz.tmp")
        XCTAssertEqual(name.placeholderName, ".ring-phone-2026-01-05.db.gz.icloud")
        XCTAssertEqual(PhoneBackupName(name.fileName), name)
        XCTAssertNil(PhoneBackupName(name.tempName))
        XCTAssertEqual(PhoneBackupName(name.placeholderName)?.day, name.day)
        XCTAssertEqual(name.tempNames, [".ring-phone-2026-01-05.db.gz.tmp"] + (1...9).map { ".ring-phone-2026-01-05.\($0).db.gz.tmp" })
        let legacy = PhoneBackupName(day: day("2026-01-05"), compressed: false)
        XCTAssertFalse(legacy.isCompressed)
        XCTAssertEqual(legacy.fileName, "ring-phone-2026-01-05.db")
        XCTAssertEqual(legacy.tempName, ".ring-phone-2026-01-05.db.tmp")
        XCTAssertEqual(legacy.placeholderName, ".ring-phone-2026-01-05.db.icloud")
        XCTAssertEqual(PhoneBackupFolder.markerTempNames,
                       [".roshi-ring-backups.json.tmp"] + (1...9).map { ".roshi-ring-backups.\($0).json.tmp" })
    }

    /// The temporary names are a numbered sequence with one fixed pattern each (a later tidy-up can tell
    /// them), and none of them is ever a phone backup, the marker, its stand-in or one of the Mac's names.
    func testTemporaryNamesAreNeverABackupTheMarkerOrTheMacs() throws {
        let copyPattern = try NSRegularExpression(pattern: "^\\.ring-phone-[0-9]{4}-[0-9]{2}-[0-9]{2}(\\.[1-9])?\\.db(\\.gz)?\\.tmp$")
        let markerPattern = try NSRegularExpression(pattern: "^\\.roshi-ring-backups(\\.[1-9])?\\.json\\.tmp$")
        var temps: [String] = []
        for iso in ["2026-11-19", "2026-01-01", "2099-12-31"] { temps += PhoneBackupName(day: day(iso)).tempNames }
        XCTAssertEqual(Set(temps).count, 30)
        XCTAssertEqual(Set(PhoneBackupFolder.markerTempNames).count, 10)
        for name in temps + PhoneBackupFolder.markerTempNames {
            let range = NSRange(name.startIndex..., in: name)
            let pattern = name.hasPrefix(".ring-phone-") ? copyPattern : markerPattern
            XCTAssertNotNil(pattern.firstMatch(in: name, range: range), name)
            for listed in [name, "." + name + ".icloud"] {
                XCTAssertNil(PhoneBackupName(listed), listed)
                XCTAssertFalse(PhoneBackupFolder.isMacName(listed), listed)
                XCTAssertNotEqual(listed, PhoneBackupFolder.markerName)
                XCTAssertNotEqual(listed, PhoneBackupFolder.markerPlaceholderName)
            }
        }
        // A folder holding only leftovers is an empty folder to the check: ready, with a marker to write.
        let leftovers = temps + PhoneBackupFolder.markerTempNames
        XCTAssertEqual(PhoneBackupFolder.verdict(names: leftovers, marker: .absent, owner: "owner-me"),
                       .ready(writeMarker: true, folder: nil))
        XCTAssertEqual(PhoneBackupName.backups(in: leftovers), [])
    }

    func testNewestPrefersTheDownloadedFile() {
        let names = [".ring-phone-2026-11-18.db.icloud", "ring-phone-2026-11-18.db", "ring-phone-2026-11-17.db",
                     "ring-2026-11-19.db", "today.json", ".ring-phone-2026-11-19.db.tmp"]
        XCTAssertEqual(PhoneBackupName.newest(in: names)?.listedName, "ring-phone-2026-11-18.db")
        XCTAssertEqual(PhoneBackupName.newest(in: [".ring-phone-2026-11-18.db.icloud", "ring-phone-2026-11-17.db"])?
            .listedName, ".ring-phone-2026-11-18.db.icloud")
        XCTAssertNil(PhoneBackupName.newest(in: ["ring-2026-11-19.db", "notes.txt"]))
        XCTAssertEqual(PhoneBackupName.backups(in: names).map(\.listedName),
                       ["ring-phone-2026-11-17.db", ".ring-phone-2026-11-18.db.icloud", "ring-phone-2026-11-18.db"])
    }

    func testDaysAreNewestFirstAndOnePerDay() {
        let names = ["ring-phone-2026-10-31.db", ".ring-phone-2026-11-18.db.icloud", "ring-phone-2026-11-18.db",
                     "ring-phone-2026-11-02.db", "photo.jpg", ".ring-phone-2026-11-19.db.icloud"]
        XCTAssertEqual(PhoneBackupName.days(in: names).map(\.iso),
                       ["2026-11-19", "2026-11-18", "2026-11-02", "2026-10-31"])
        XCTAssertEqual(PhoneBackupName.days(in: []), [])
    }

    func testNamesCarryNoIdentifiers() {
        let address = try! NSRegularExpression(pattern: "([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}")
        let uuid = try! NSRegularExpression(pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-")
        var produced: [String] = [PhoneBackupFolder.markerName, PhoneBackupFolder.markerPlaceholderName]
        produced += PhoneBackupFolder.markerTempNames
        for iso in ["2026-11-19", "2026-01-01", "2099-12-31"] {
            let name = PhoneBackupName(day: day(iso))
            produced += [name.fileName, name.placeholderName] + name.tempNames
        }
        XCTAssertTrue(produced.contains(PhoneBackupFolder.markerTempName))
        for name in produced {
            let range = NSRange(name.startIndex..., in: name)
            XCTAssertNil(address.firstMatch(in: name, range: range), name)
            XCTAssertNil(uuid.firstMatch(in: name, range: range), name)
            XCTAssertFalse(name.contains("R0" + "9_"), name)   // the ring name's form, built so no ring name is written here
        }
    }

    // MARK: - Whose copy is today's file

    private let folder = "folder-a"

    func testOwnCopyNeedsFolderDayAndSize() {
        let d = day("2026-11-19")
        let listing = [ListedBackup(name: "ring-phone-2026-11-19.db", bytes: 4096)]
        let mine = WrittenCopy(folder: folder, day: "2026-11-19", bytes: 4096)
        XCTAssertTrue(PhoneBackupRetention.isOwnCopy(day: d, listing: listing, written: [mine], folder: folder))
        // Another folder number, another day, another size, or nothing written: not this install's.
        XCTAssertFalse(PhoneBackupRetention.isOwnCopy(day: d, listing: listing, written: [mine], folder: "folder-b"))
        XCTAssertFalse(PhoneBackupRetention.isOwnCopy(
            day: d, listing: listing, written: [WrittenCopy(folder: folder, day: "2026-11-18", bytes: 4096)], folder: folder))
        XCTAssertFalse(PhoneBackupRetention.isOwnCopy(
            day: d, listing: listing, written: [WrittenCopy(folder: folder, day: "2026-11-19", bytes: 4097)], folder: folder))
        XCTAssertFalse(PhoneBackupRetention.isOwnCopy(day: d, listing: listing, written: [], folder: folder))
        XCTAssertFalse(PhoneBackupRetention.isOwnCopy(day: d, listing: listing, written: [mine], folder: ""))
    }

    func testAStandInOrAMissingFileIsNeverOwn() {
        let d = day("2026-11-19")
        let mine = WrittenCopy(folder: folder, day: "2026-11-19", bytes: 4096)
        XCTAssertFalse(PhoneBackupRetention.isOwnCopy(
            day: d, listing: [ListedBackup(name: ".ring-phone-2026-11-19.db.icloud", bytes: nil)], written: [mine],
            folder: folder))
        XCTAssertFalse(PhoneBackupRetention.isOwnCopy(
            day: d, listing: [ListedBackup(name: "ring-phone-2026-11-19.db", bytes: nil)], written: [mine], folder: folder))
        XCTAssertFalse(PhoneBackupRetention.isOwnCopy(
            day: d, listing: [ListedBackup(name: "ring-phone-2026-11-18.db", bytes: 4096)], written: [mine], folder: folder))
    }

    func testWrittenCopyKeepsItsThreeFields() throws {
        let copy = WrittenCopy(folder: "f", day: "2026-11-19", bytes: 12)
        let data = try JSONEncoder().encode(copy)
        XCTAssertEqual(try JSONDecoder().decode(WrittenCopy.self, from: data), copy)
        let keys = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys.sorted()
        XCTAssertEqual(keys, ["bytes", "day", "folder"])
    }
}
