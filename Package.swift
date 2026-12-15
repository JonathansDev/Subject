// swift-tools-version: 6.2
import PackageDescription

// Every target is built with Swift 6 language mode (strict concurrency), strict memory safety and
// warnings as errors. FugueCheck is deliberately absent from `products`: shipping Fugue never
// includes it, and only test targets may depend on it (CI's `Dependencies` step checks both).
let settings: [SwiftSetting] = [
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "Fugue",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "FugueCheck", swiftSettings: settings),
        .executableTarget(name: "FugueCI", swiftSettings: settings),
        .testTarget(name: "FugueCheckTests", dependencies: ["FugueCheck"], swiftSettings: settings),
    ],
    swiftLanguageModes: [.v6]
)
