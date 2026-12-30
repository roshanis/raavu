// swift-tools-version:6.0
// The Ask Raavu trial: runs made-up questions through Apple's on-device model on this Mac, the same job
// the phone gives it (suggest the closest question on Ask's fixed list for a question that is not on it),
// checks each reply with the phone's own rules (RingDiaryCore's AskQuestions), and prints counts. macOS 26 or later with Apple
// Intelligence. Run from the repository root:
//     swift run --package-path tools/ask-trial -c release AskTrial
// Nothing is sent anywhere: the model runs on this Mac. Every night and question is made up.
import PackageDescription

let package = Package(
    name: "AskTrial",
    platforms: [.macOS("26.0")],   // the string form: .v26 needs tools version 6.2
    dependencies: [.package(path: "../../ios/RingDiaryCore"), .package(path: "../../ios/RingKit")],
    targets: [
        .executableTarget(name: "AskTrial",
                          dependencies: [.product(name: "AskTrialScoring", package: "RingDiaryCore"),
                                         .product(name: "RingDiaryCore", package: "RingDiaryCore"),
                                         .product(name: "RingKit", package: "RingKit")]),
    ],
    swiftLanguageModes: [.v5]
)
