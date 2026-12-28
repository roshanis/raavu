import Foundation
import XCTest
@testable import RingTestSupport

final class TestPathsTests: XCTestCase {
    func testExistingPrimaryPathIsUnchangedEvenWhenEnvIsSet() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringkit-testpaths-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let primary = dir.appendingPathComponent("golden.json")
        try Data("{}".utf8).write(to: primary)
        let resolved = TestPaths.resolve(primary: primary, repoRelative: "ios/RingKit/Tests/Golden/other.json",
                                         environment: ["RAAVU_TEST_ROOT": "/nonexistent-root"])
        XCTAssertEqual(resolved, primary)
    }

    func testMissingPrimaryFallsBackToEnvRootAndMissingFixtureThrowsLoudly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringkit-testpaths-\(UUID().uuidString)", isDirectory: true)
        let nested = dir.appendingPathComponent("ios/RingKit/Tests/Golden", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let staged = nested.appendingPathComponent("sample.json")
        try Data("{\"ok\":true}".utf8).write(to: staged)

        let missingPrimary = dir.appendingPathComponent("does-not-exist.json")
        let fallback = TestPaths.resolve(primary: missingPrimary,
                                         repoRelative: "ios/RingKit/Tests/Golden/sample.json",
                                         environment: ["RAAVU_TEST_ROOT": dir.path])
        XCTAssertEqual(fallback.standardizedFileURL, staged.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: fallback), Data("{\"ok\":true}".utf8))

        let missingBoth = TestPaths.resolve(primary: missingPrimary,
                                            repoRelative: "ios/RingKit/Tests/Golden/missing.json",
                                            environment: ["RAAVU_TEST_ROOT": dir.path])
        XCTAssertThrowsError(try Data(contentsOf: missingBoth))

        let missingWithoutEnv = TestPaths.resolve(primary: missingPrimary,
                                                  repoRelative: "ios/RingKit/Tests/Golden/missing.json",
                                                  environment: [:])
        XCTAssertEqual(missingWithoutEnv, missingPrimary)
        XCTAssertThrowsError(try Data(contentsOf: missingWithoutEnv))
    }
}
