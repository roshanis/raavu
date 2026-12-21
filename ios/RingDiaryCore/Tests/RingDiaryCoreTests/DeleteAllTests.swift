import XCTest
@testable import RingDiaryCore

final class DeleteAllTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("delete-all-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    func testTheMarkIsWrittenKeptAndRemoved() {
        let mark = DeleteAllMark(in: root.appendingPathComponent("Application Support"))
        XCTAssertFalse(mark.isSet)
        XCTAssertTrue(mark.set())
        XCTAssertTrue(mark.isSet)
        XCTAssertTrue(mark.set(), "a second confirmation keeps the mark")
        XCTAssertTrue(mark.clear())
        XCTAssertFalse(mark.isSet)
        XCTAssertTrue(mark.clear(), "nothing to remove is fine")
    }

    func testAMarkThatCannotBeWrittenSaysSo() throws {
        try write("a-file")
        XCTAssertFalse(DeleteAllMark(in: root.appendingPathComponent("a-file")).set())
    }

    func testTheRingFolderGoesWithEveryFileInItAndTheMarkStays() throws {
        for name in ["ring.db", "ring.db-wal", "ring.db-shm", "day-tags.json", "day-tags.json.damaged-2",
                     "morning-checkins.json", "experiments.json", "health-export.db", "later/new-file"] {
            try write("Ring/" + name)
        }
        let mark = DeleteAllMark(in: root)
        XCTAssertTrue(mark.set())
        XCTAssertTrue(DeleteAllData.removeFolder(root.appendingPathComponent("Ring")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [DeleteAllMark.fileName])
        XCTAssertTrue(DeleteAllData.removeFolder(root.appendingPathComponent("Ring")), "already gone")
    }

    func testTheTemporaryFolderIsEmptiedAndAMissingOneIsEmpty() throws {
        try write("tmp/phone-backup-1/ring.db")
        try write("tmp/other")
        let tmp = root.appendingPathComponent("tmp")
        XCTAssertTrue(DeleteAllData.emptyTemporary(tmp) { _ in true })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tmp.path), [])
        XCTAssertTrue(DeleteAllData.emptyTemporary(root.appendingPathComponent("none")) { _ in true })
        // Not a folder: it can't be read, so it can't be called empty.
        try write("file")
        XCTAssertFalse(DeleteAllData.emptyTemporary(root.appendingPathComponent("file")) { _ in true })
    }

    func testEverySettingGoesAndAnotherDomainStays() throws {
        let ours = "delete-all-test-" + UUID().uuidString, other = ours + "-other"
        let mine = try XCTUnwrap(UserDefaults(suiteName: ours)), theirs = try XCTUnwrap(UserDefaults(suiteName: other))
        defer { theirs.removePersistentDomain(forName: other) }
        mine.set("ring", forKey: "ringsync.ring-name")
        mine.set(true, forKey: "a-setting-added-later")
        theirs.set(1, forKey: "kept")
        XCTAssertTrue(DeleteAllData.removeSettings(domain: ours, from: mine))
        XCTAssertNil(mine.object(forKey: "ringsync.ring-name"))
        XCTAssertNil(mine.object(forKey: "a-setting-added-later"))
        XCTAssertEqual(theirs.integer(forKey: "kept"), 1)
    }

    func testAStartWithTheMarkFinishesBeforeAnythingOpens() {
        XCTAssertEqual(DeleteAllState.atStart(markSet: false), .none)
        XCTAssertEqual(DeleteAllState.atStart(markSet: true), .finishing)
        XCTAssertFalse(DeleteAllState.none.blocksWork)
        for state in [DeleteAllState.working, .finishing, .closeRaavu, .failed([.settings])] {
            XCTAssertTrue(state.blocksWork, "\(state)")
        }
        // While Face ID is asked, the page stays, so a "no" comes back to it.
        XCTAssertFalse(DeleteAllState.working.hidesApp)
        for state in [DeleteAllState.finishing, .closeRaavu, .failed([])] { XCTAssertTrue(state.hidesApp, "\(state)") }
    }

    /// The mark goes only after a complete pass by an app that had nothing open.
    func testTheMarkGoesOnlyWhenNothingIsLeftAndNothingWasOpen() {
        var cleared = 0
        let clear = { () -> Bool in cleared += 1; return true }
        XCTAssertEqual(DeleteAllState.after(left: [.ringData], opened: false, clearMark: clear), .failed([.ringData]))
        XCTAssertEqual(DeleteAllState.after(left: [.widget], opened: true, clearMark: clear), .failed([.widget]))
        XCTAssertEqual(DeleteAllState.after(left: [], opened: true, clearMark: clear), .closeRaavu)
        XCTAssertEqual(cleared, 0)
        XCTAssertEqual(DeleteAllState.after(left: [], opened: false, clearMark: clear), .none)
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(DeleteAllState.after(left: [], opened: false, clearMark: { false }), .failed([]))
    }

    func testWordsNameWhatIsLeftAndWhatStays() {
        XCTAssertTrue(DeleteAllWording.failedBody([.ringData, .settings]).contains("Still here: ring data, settings."))
        XCTAssertFalse(DeleteAllWording.failedBody([]).contains("Still here"))
        let stays = DeleteAllWording.stays.joined(separator: " ")
        for word in ["ring's own memory", "backups", "key", "Reports", "iCloud"] { XCTAssertTrue(stays.contains(word), word) }
        XCTAssertTrue(DeleteAllWording.staysInHealth.contains("Health app"))
        // Each reason for stopping says that nothing in Raavu was lost.
        for text in [DeleteAllWording.busy, DeleteAllWording.notConfirmed, DeleteAllWording.couldNotStart] {
            XCTAssertTrue(text.lowercased().contains("nothing"), text)
        }
        XCTAssertTrue(DeleteAllWording.healthFailed.contains("was kept"))
    }
}
