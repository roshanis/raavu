// swift-tools-version:6.0
// The part of Ring Diary that has no screens: reading today.json, the app's refresh date, and
// the wording. Tested with `swift test` on Linux and macOS (see .github/workflows/ci.yml).
import PackageDescription

let package = Package(
    name: "RingDiaryCore",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "RingDiaryCore", targets: ["RingDiaryCore"]),
        // For tools/ask-trial, never in the app: how the trial counts what Apple Intelligence suggests.
        .library(name: "AskTrialScoring", targets: ["AskTrialScoring"]),
    ],
    targets: [
        .target(name: "RingDiaryCore"),
        .target(name: "AskTrialScoring", dependencies: ["RingDiaryCore"]),
        .testTarget(name: "RingDiaryCoreTests", dependencies: ["RingDiaryCore"], exclude: ["Fixtures"]),
        .testTarget(name: "AskTrialScoringTests", dependencies: ["AskTrialScoring", "RingDiaryCore"]),
    ],
    swiftLanguageModes: [.v5]
)
