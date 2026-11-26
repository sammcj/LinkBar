// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LinkBar",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "CameraKit", targets: ["CameraKit"]),
        .library(name: "Insta360Driver", targets: ["Insta360Driver"]),
        .library(name: "CameraDrivers", targets: ["CameraDrivers"]),
        .library(name: "LinkBarUpdater", targets: ["LinkBarUpdater"]),
        .executable(name: "linkctl", targets: ["linkctl"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
        // Self-update from the gated feed, see RELEASING.md. Only the app links it. An exact version, because the Xcode
        // project is generated and keeps no pin of its own, and the tools that sign the feed must match the framework.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(name: "CameraKit"),
        .target(name: "Insta360Driver", dependencies: ["CameraKit"]),
        .target(name: "CameraDrivers", dependencies: ["CameraKit", "Insta360Driver"]),
        .executableTarget(
            name: "linkctl",
            dependencies: [
                "CameraKit",
                "CameraDrivers",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .target(name: "LinkBarUpdater", dependencies: [.product(name: "Sparkle", package: "Sparkle")]),
        .testTarget(name: "LinkBarUpdaterTests", dependencies: ["LinkBarUpdater"]),
        // A fake transport and a captured probe of real hardware, shared by the test targets.
        .target(name: "CameraKitTestSupport", dependencies: ["CameraKit"], resources: [.copy("Fixtures")]),
        .testTarget(name: "CameraKitTests", dependencies: ["CameraKit", "CameraKitTestSupport"]),
        .testTarget(
            name: "Insta360DriverTests",
            dependencies: ["CameraKit", "Insta360Driver", "CameraDrivers", "CameraKitTestSupport"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
