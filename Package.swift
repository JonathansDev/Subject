// swift-tools-version: 6.2
import PackageDescription

// Every target is built with Swift 6 language mode (strict concurrency), strict memory safety and
// warnings as errors. FugueCheck, FugueCI and benchmark executables are deliberately absent from
// `products`: shipping Fugue never includes them, and only test targets and benchmark executables
// may depend on FugueCheck (CI's `Dependencies` step checks both).
let settings: [SwiftSetting] = [
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "Fugue",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "FugueCommands", targets: ["FugueCommands"]),
        .library(name: "FugueText", targets: ["FugueText"]),
    ],
    targets: [
        .target(name: "FugueCheck", swiftSettings: settings),
        .target(
            name: "FugueCommands",
            swiftSettings: settings
        ),
        .target(
            name: "FugueText",
            dependencies: ["FugueCommands"],
            swiftSettings: settings
        ),
        .executableTarget(name: "FugueCI", swiftSettings: settings),
        .executableTarget(
            name: "FugueCommandsBenchmarks",
            dependencies: ["FugueCommands", "FugueCheck"],
            path: "Benchmarks/FugueCommands",
            swiftSettings: settings
        ),
        .executableTarget(
            name: "FugueTextBenchmarks",
            dependencies: ["FugueText", "FugueCommands", "FugueCheck"],
            path: "Benchmarks/FugueText",
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueCheckTests",
            dependencies: ["FugueCheck"],
            exclude: ["Mutants"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueCommandsTests",
            dependencies: ["FugueCommands", "FugueCheck"],
            exclude: ["Mutants"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueTextTests",
            dependencies: ["FugueText", "FugueCommands", "FugueCheck"],
            exclude: ["Mutants"],
            swiftSettings: settings
        ),
    ],
    swiftLanguageModes: [.v6]
)
