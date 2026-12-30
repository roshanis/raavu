// RingKitTests: corrected sleep times in Your backups (issue 298). Made-up nights in temporary folders only.
import XCTest
@testable import RingKit

final class SleepTimesBackupTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent(SleepTimes.fileName) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sleep-times-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func m(_ text: String) -> WallMinute { WallMinute(iso: text)! }
    private func day(_ text: String) -> RingDay { RingDay(iso: text)! }
    private func times(_ nights: [String: SleepCorrection]) -> SleepTimes {
        nights.reduce(into: SleepTimes()) { $0[day($1.key)] = $1.value }
    }
    private func data(_ nights: [String: SleepCorrection]) throws -> Data {
        try times(nights).write(to: file)
        return try Data(contentsOf: file)
    }

    private var late: SleepCorrection { SleepCorrection(start: m("2026-11-01T23:00")) }
    private var early: SleepCorrection { SleepCorrection(end: m("2026-11-02T06:30")) }

    /// Promise D7: a restore adds what isn't here and changes nothing that is.
    func test_D7_aRestoreOnlyAddsCorrectedNights() throws {
        let backup = try XCTUnwrap(SleepTimes.inBackup(try data(["2026-11-02": late, "2026-11-03": early, "2026-11-04": late])))
        var here = times(["2026-11-02": early, "2026-11-04": late, "2026-11-05": early])
        XCTAssertEqual(here.add(backup), SleepTimes.Added(new: 1, same: 1, kept: 1))
        XCTAssertEqual(here, times(["2026-11-02": early, "2026-11-03": early, "2026-11-04": late, "2026-11-05": early]))
        XCTAssertEqual(here.add(backup), SleepTimes.Added(same: 2, kept: 1))
        var empty = SleepTimes()
        XCTAssertEqual(empty.add(backup), SleepTimes.Added(new: 3))
        XCTAssertEqual(empty, backup)
    }

    func testAFileThisVersionCantReadBringsNothing() {
        for text in ["", "{", #"{"kind":"raavu-sleep-times","nights":{},"schema":2}"#,
                     #"{"kind":"raavu-sleep-times","nights":{"2026-11-02":{}},"schema":1}"#] {
            XCTAssertNil(SleepTimes.inBackup(Data(text.utf8)), text)
        }
    }

    /// As for the tags: a corrected night that is gone or has other times since keeps the earlier copy of the day.
    func testWhetherANewCopyHoldsTheEarlierOne() throws {
        let one = try data(["2026-11-02": late]), two = try data(["2026-11-02": late, "2026-11-03": early])
        let changed = try data(["2026-11-02": early, "2026-11-03": early]), none = try data([:])
        XCTAssertTrue(SleepTimes.holdsAll(of: one, in: two))
        XCTAssertTrue(SleepTimes.holdsAll(of: none, in: one))
        XCTAssertFalse(SleepTimes.holdsAll(of: two, in: one))
        XCTAssertFalse(SleepTimes.holdsAll(of: one, in: changed))
        XCTAssertFalse(SleepTimes.holdsAll(of: one, in: Data("{".utf8)))
        XCTAssertFalse(SleepTimes.holdsAll(of: Data("{".utf8), in: two))
        // Before an old copy is cleared out, other times since are no reason to keep it. A night that is gone is.
        XCTAssertTrue(SleepTimes.holdsAll(of: one, in: changed, changedSince: true))
        XCTAssertFalse(SleepTimes.holdsAll(of: two, in: one, changedSince: true))
        XCTAssertFalse(SleepTimes.holdsAll(of: Data("{".utf8), in: two, changedSince: true))
    }

    func testWhatIsWrongWithTheFile() throws {
        XCTAssertNil(SleepTimes.damagedBytes(at: file))
        _ = try data(["2026-11-02": late])
        XCTAssertNil(SleepTimes.damagedBytes(at: file))
        try Data("{broken".utf8).write(to: file)
        XCTAssertEqual(SleepTimes.damagedBytes(at: file), Data("{broken".utf8))
    }
}
