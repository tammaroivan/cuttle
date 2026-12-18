// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Cuttle",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Cuttle", targets: ["Cuttle"]),
        .executable(name: "cuttle-bench", targets: ["cuttle-bench"]),
        .library(name: "CuttleCore", targets: ["CuttleCore"]),
    ],
    targets: [
        // Detection and masking. No AppKit, so it can be tested and benchmarked headless.
        .target(name: "CuttleCore"),
        // The menu bar app.
        .executableTarget(name: "Cuttle", dependencies: ["CuttleCore"]),
        // Runs Benchmarks/corpus and prints the accuracy table (docs/ACCURACY.md).
        .executableTarget(name: "cuttle-bench", dependencies: ["CuttleCore"]),
        .testTarget(name: "CuttleCoreTests", dependencies: ["CuttleCore"]),
    ]
)
