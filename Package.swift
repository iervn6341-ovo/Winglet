// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "CyberduckSwift",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Cyberduck", targets: ["CyberduckApp"]),
        .library(name: "DuckCore", targets: ["DuckCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/Citadel.git", from: "0.12.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.60.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
    ],
    targets: [
        .target(
            name: "DuckCore",
            dependencies: [
                .product(name: "Citadel", package: "Citadel"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "CyberduckApp",
            dependencies: ["DuckCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DuckCoreTests",
            dependencies: ["DuckCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
