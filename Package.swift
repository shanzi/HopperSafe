// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "HopperSafe",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "HopperSafe",
            path: "Sources/HopperSafe"
        )
    ],
    swiftLanguageModes: [.v5]
)
