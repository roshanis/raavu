import Foundation
import XCTest
@testable import RingDiaryCore

final class MacFolderTests: XCTestCase {
    private let old = Data([1]), new = Data([2]), other = Data([3])
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mac-folder-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    // MARK: the bookmark and the name

    func testARenamedFolderKeepsItsNewBookmarkAndNameTogether() throws {
        let keep = try XCTUnwrap(MacFolderFound(used: old, fresh: new, name: "Renamed").keep(saved: old))
        XCTAssertEqual(keep.bookmark, new)
        XCTAssertEqual(keep.name, "Renamed")
    }

    func testWithoutANewBookmarkTheOldOneStaysAndTheNameIsUpdated() throws {
        let keep = try XCTUnwrap(MacFolderFound(used: old, fresh: nil, name: "Renamed").keep(saved: old))
        XCTAssertEqual(keep.bookmark, old)
        XCTAssertEqual(keep.name, "Renamed")
    }

    func testAFolderPickedInTheMeantimeStands() {
        let found = MacFolderFound(used: old, fresh: new, name: "Renamed")
        XCTAssertNil(found.keep(saved: other))
        XCTAssertNil(found.keep(saved: nil), "nothing is kept again after Delete all my data")
    }

    // MARK: the app's copy of the Mac's summary

    private func make(_ path: String, _ text: String = "{}") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func isThere(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testOnlyTheAppsOwnCopyGoes() throws {
        let copy = try make("Ring/today.json"), data = try make("Ring/ring.db"), tags = try make("Ring/day-tags.json")
        let picked = try make("Picked/today.json")
        OldSummaryCopy.remove(from: root.appendingPathComponent("Ring"))
        XCTAssertFalse(isThere(copy))
        for kept in [data, tags, picked] { XCTAssertTrue(isThere(kept), kept.lastPathComponent) }
        OldSummaryCopy.remove(from: root.appendingPathComponent("Ring"))
        OldSummaryCopy.remove(from: root.appendingPathComponent("Missing"))
        XCTAssertFalse(isThere(root.appendingPathComponent("Missing")), "nothing is made")
        XCTAssertTrue(isThere(data))
    }

    func testALinkOrAFolderInItsPlaceIsLeftAlone() throws {
        let files = FileManager.default
        let picked = try make("Picked/today.json")
        // The app's folder is a link to the picked one.
        let linked = root.appendingPathComponent("Linked")
        try files.createSymbolicLink(at: linked, withDestinationURL: picked.deletingLastPathComponent())
        OldSummaryCopy.remove(from: linked)
        XCTAssertTrue(isThere(picked))
        // The copy is a link to the picked file.
        let other = try make("Other/ring.db").deletingLastPathComponent()
        try files.createSymbolicLink(at: other.appendingPathComponent("today.json"), withDestinationURL: picked)
        OldSummaryCopy.remove(from: other)
        XCTAssertTrue(isThere(picked))
        // A folder has the copy's name.
        let inside = try make("Third/today.json/note.txt")
        OldSummaryCopy.remove(from: root.appendingPathComponent("Third"))
        XCTAssertTrue(isThere(inside))
    }
}
