// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "FugueMutate",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "FugueMutate", targets: ["FugueMutate"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax", exact: "604.0.0"),
    ],
    targets: [
        .target(
            name: "FugueMutateCore",
            dependencies: [
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
            ],
            swiftSettings: settings
        ),
        .executableTarget(
            name: "FugueMutate",
            dependencies: ["FugueMutateCore"],
            swiftSettings: settings
        ),
        .testTarget(
            name: "FugueMutateTests",
            dependencies: [
                "FugueMutateCore",
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
            ],
            swiftSettings: settings
        ),
    ],
    swiftLanguageModes: [.v6]
)
