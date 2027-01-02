// swift-tools-version:6.0
// Raavu Android engine bridge: connects Kotlin/JNI to the shared RingKit and RingDiaryCore packages.
// Local package dependencies only (no remote URLs, no third-party Swift packages).
import PackageDescription

let package = Package(
    name: "RaavuEngine",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "RaavuEngine", targets: ["RaavuEngine"]),
        .library(name: "RaavuEngineJNI", type: .dynamic, targets: ["RaavuEngineJNI"]),
    ],
    dependencies: [
        .package(path: "../../ios/RingKit"),
        .package(path: "../../ios/RingDiaryCore"),
    ],
    targets: [
        .target(
            name: "CRaavuZlib",
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        ),
        .target(
            name: "RaavuEngine",
            dependencies: [
                "CRaavuZlib",
                .product(name: "RingKit", package: "RingKit"),
                .product(name: "RingSync", package: "RingKit"),
                .product(name: "RingHealth", package: "RingKit"),
                .product(name: "RingDiaryCore", package: "RingDiaryCore"),
            ],
            linkerSettings: [
                .linkedLibrary("android", .when(platforms: [.android])),
            ]
        ),
        .target(
            name: "RaavuEngineJNI",
            dependencies: ["RaavuEngine"]
        ),
        .testTarget(
            name: "RaavuEngineTests",
            dependencies: [
                "RaavuEngine",
                "RaavuEngineJNI",
                .product(name: "RingKit", package: "RingKit"),
                .product(name: "RingSync", package: "RingKit"),
                .product(name: "RingHealth", package: "RingKit"),
                .product(name: "RingDiaryCore", package: "RingDiaryCore"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
