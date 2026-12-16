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
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "FugueCommands", targets: ["FugueCommands"])
    ],
    targets: [
        .target(name: "FugueCheck", swiftSettings: settings),
        .target(
            name: "FugueCommands",
            resources: [.process("Resources")],
            swiftSettings: settings
        ),
        .executableTarget(name: "FugueCI", swiftSettings: settings),
        .executableTarget(
            name: "FugueCommandsBenchmarks",
            dependencies: ["FugueCommands", "FugueCheck"],
            path: "Benchmarks/FugueCommands",
            swiftSettings: settings
        ),
        .testTarget(name: "FugueCheckTests", dependencies: ["FugueCheck"], swiftSettings: settings),
        .testTarget(
            name: "FugueCommandsTests",
            dependencies: ["FugueCommands", "FugueCheck"],
            swiftSettings: settings
        ),
    ],
    swiftLanguageModes: [.v6]
)
