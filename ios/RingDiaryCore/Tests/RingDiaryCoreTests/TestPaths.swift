import Foundation
import XCTest

enum TestPaths {
    /// Returns `primary` unchanged whenever that file or directory exists (Mac, Linux, iOS).
    /// When cross-compiled tests run on another host (such as Android), `#filePath` names the build
    /// host; if `RAAVU_TEST_ROOT` is set, resolve `repoRelative` under it. Never skips: a missing
    /// file still fails loudly when opened.
    static func resolve(primary: URL, repoRelative: String,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if FileManager.default.fileExists(atPath: primary.path) { return primary }
        if let root = environment["RAAVU_TEST_ROOT"], !root.isEmpty {
            return URL(fileURLWithPath: root).appendingPathComponent(repoRelative)
        }
        return primary
    }
}

final class TestPathsTests: XCTestCase {
    func testExistingPrimaryPathIsUnchangedEvenWhenEnvIsSet() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("testpaths-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let primary = dir.appendingPathComponent("fixture.json")
        try Data("{}".utf8).write(to: primary)
        let resolved = TestPaths.resolve(primary: primary, repoRelative: "other/fixture.json",
                                         environment: ["RAAVU_TEST_ROOT": "/nonexistent-root"])
        XCTAssertEqual(resolved, primary)
    }

    func testMissingPrimaryFallsBackToEnvRootAndMissingFixtureThrowsLoudly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("testpaths-\(UUID().uuidString)", isDirectory: true)
        let nested = dir.appendingPathComponent("ios/RingDiaryCore/Tests/RingDiaryCoreTests/Fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let staged = nested.appendingPathComponent("today-demo.json")
        try Data("{\"ok\":true}".utf8).write(to: staged)

        let missingPrimary = dir.appendingPathComponent("does-not-exist.json")
        let fallback = TestPaths.resolve(primary: missingPrimary,
                                         repoRelative: "ios/RingDiaryCore/Tests/RingDiaryCoreTests/Fixtures/today-demo.json",
                                         environment: ["RAAVU_TEST_ROOT": dir.path])
        XCTAssertEqual(fallback.standardizedFileURL, staged.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: fallback), Data("{\"ok\":true}".utf8))

        let missingBoth = TestPaths.resolve(primary: missingPrimary,
                                            repoRelative: "missing/file.json",
                                            environment: ["RAAVU_TEST_ROOT": dir.path])
        XCTAssertThrowsError(try Data(contentsOf: missingBoth))

        let missingWithoutEnv = TestPaths.resolve(primary: missingPrimary,
                                                  repoRelative: "missing/file.json",
                                                  environment: [:])
        XCTAssertEqual(missingWithoutEnv, missingPrimary)
        XCTAssertThrowsError(try Data(contentsOf: missingWithoutEnv))
    }
}
