// swift-tools-version:6.0
// RingKit: the phone's ring toolkit (time, packets, the guard, decoders, storage, ingest, scores).
// Foundation only, so it builds and tests on Linux and on iOS/macOS. Each module has one source
// of truth, listed in ios/RingKit/README.md. Tested with `swift test --package-path ios/RingKit`.
import PackageDescription

/// SQLite comes from Apple's SQLite3 module on Apple platforms, from the CSQLite system library
/// (libsqlite3-dev) on Linux, and from the bundled official amalgamation (CSQLiteAndroid) on Android.
/// Sources pick one with `#if canImport(SQLite3)`.
let sqliteOnLinux: Target.Dependency = .target(name: "CSQLite", condition: .when(platforms: [.linux]))
let sqliteOnAndroid: Target.Dependency = .target(name: "CSQLiteAndroid", condition: .when(platforms: [.android]))
let zlibOnLinux: Target.Dependency = .target(name: "CZlib", condition: .when(platforms: [.linux]))
let zlibOnAndroid: Target.Dependency = .target(name: "CZlibAndroid", condition: .when(platforms: [.android]))

let package = Package(
    name: "RingKit",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "RingKit", targets: ["RingKit"]),
        .library(name: "RingSync", targets: ["RingSync"]),
        .library(name: "RingHealth", targets: ["RingHealth"]),
        .library(name: "RingReport", targets: ["RingReport"]),
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .systemLibrary(name: "CZlib", pkgConfig: "zlib", providers: [.apt(["zlib1g-dev"])]),
        .target(name: "CSQLiteAndroid", exclude: ["vendor"]),
        .target(name: "CZlibAndroid"),

        .target(name: "RingTime"),
        .target(name: "RingProtocol", dependencies: ["RingTime"]),
        .target(name: "RingGuard", dependencies: ["RingProtocol", "RingTime"]),
        .target(name: "RingDecode", dependencies: ["RingTime"]),
        .target(name: "RingStore", dependencies: ["RingTime", sqliteOnLinux, sqliteOnAndroid, zlibOnLinux, zlibOnAndroid],
                linkerSettings: [.linkedLibrary("z", .when(platforms: [.iOS, .macOS, .android]))]),
        // RingIngest calls RingDecode's decoders through RingDecodeAdapter (its RingReplyDecoding).
        .target(name: "RingIngest", dependencies: ["RingDecode", "RingStore", "RingTime"]),
        .target(name: "RingScores", dependencies: ["RingStore", "RingTime"]),
        .target(name: "RingKit", dependencies: [
            "RingTime", "RingProtocol", "RingGuard", "RingDecode", "RingStore", "RingIngest", "RingScores",
        ]),
        // RingSync: the phone's sync engine. The engine and the RingLink transport protocol build everywhere;
        // FakeRing, and with it the tests, only in Debug; CoreBluetoothLink only where CoreBluetooth exists.
        .target(name: "RingSync", dependencies: ["RingKit", "RingGuard", "RingProtocol", "RingTime"],
                linkerSettings: [.linkedFramework("CoreBluetooth", .when(platforms: [.iOS, .macOS]))]),
        // RingHealth: the log of the ring clock sets the phone made (ClockSet, ClockSetLog), the map from the
        // ring's wall clock to real moments (RingClockMap), the mapping of stored steps slots and nights
        // to the samples wanted in Health (HealthMapping), the plan of an export run (HealthPlan), the ledger
        // of what was written, in a SQLite database of its own (HealthLedger), and the run through a writer
        // protocol (HealthExporter; FakeHealthWriter for tests). Not part of the RingKit umbrella; the app
        // imports it as its own product.
        .target(name: "RingHealth", dependencies: ["RingStore", "RingTime"]),
        // RingReport: the report for the doctor (30, 60 or 90 days of the app's day metrics, summarised),
        // and its two files. Not part of the RingKit umbrella; the app imports it as its own product.
        .target(name: "RingReport", dependencies: ["RingScores", "RingTime"]),

        // For tests only, in no product: the readers of the golden files.
        .target(name: "RingTestSupport", dependencies: ["RingStore", "RingTime"], path: "Tests/RingTestSupport"),

        .testTarget(name: "RingTimeTests", dependencies: ["RingTime"]),
        .testTarget(name: "RingProtocolTests", dependencies: ["RingProtocol", "RingTime"]),
        .testTarget(name: "RingGuardTests", dependencies: ["RingGuard", "RingProtocol", "RingTime"], exclude: ["Golden"]),
        .testTarget(name: "RingDecodeTests", dependencies: ["RingDecode", "RingTime"], exclude: ["Golden"]),
        .testTarget(name: "RingStoreTests", dependencies: ["RingTestSupport", "RingStore", "RingTime"]),
        .testTarget(name: "RingIngestTests", dependencies: ["RingTestSupport", "RingIngest", "RingDecode", "RingStore", "RingTime"]),
        .testTarget(name: "RingScoresTests", dependencies: ["RingTestSupport", "RingScores", "RingStore", "RingTime"], exclude: ["Golden"]),
        .testTarget(name: "RingKitTests", dependencies: [
            "RingTestSupport", "RingKit", "RingDecode", "RingIngest", "RingScores", "RingStore", "RingTime",
        ], exclude: ["Golden"]),
        .testTarget(name: "RingSyncTests", dependencies: [
            "RingSync", "RingKit", "RingGuard", "RingProtocol", "RingStore", "RingTime", "RingHealth",
        ]),
        // RingScores only for `@testable import RingScores` (its stage sums are internal).
        .testTarget(name: "RingHealthTests", dependencies: ["RingHealth", "RingKit", "RingStore", "RingTime", "RingScores"]),
        .testTarget(name: "RingReportTests", dependencies: ["RingReport", "RingScores", "RingTime"]),
    ],
    swiftLanguageModes: [.v5]
)
