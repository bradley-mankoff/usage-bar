// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "UsageBar",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "UsageBar", targets: ["UsageBar"]),
        .executable(name: "usage-bar-snapshot", targets: ["UsageBarSnapshot"]),
        .executable(name: "usage-bar-config", targets: ["UsageBarConfig"]),
        .library(name: "UsageCore", targets: ["UsageCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/bradley-mankoff/bar-kit.git", from: "0.1.0"),
    ],
    targets: [
        .target(
            name: "UsageCore",
            dependencies: [.product(name: "BarSnapshot", package: "bar-kit")],
            path: "Sources/UsageCore"
        ),
        .executableTarget(
            name: "UsageBar",
            dependencies: [
                "UsageCore",
                .product(name: "BarSnapshot", package: "bar-kit"),
            ],
            path: "Sources/UsageBar"
        ),
        // The snapshot program: one fresh poll printed as one Bar Snapshot.
        // It links UsageCore and bar-kit's Foundation-only BarSnapshot,
        // never SwiftUI, so it starts without a window server.
        .executableTarget(
            name: "UsageBarSnapshot",
            dependencies: [
                "UsageCore",
                .product(name: "BarSnapshot", package: "bar-kit"),
            ],
            path: "Sources/UsageBarSnapshot"
        ),
        // The settings program: one checked get/set against the settings
        // file, built on bar-kit's config command entry point. Like the
        // snapshot program it never touches SwiftUI.
        .executableTarget(
            name: "UsageBarConfig",
            dependencies: [
                "UsageCore",
                .product(name: "BarSnapshot", package: "bar-kit"),
            ],
            path: "Sources/UsageBarConfig"
        ),
        .testTarget(
            name: "UsageCoreTests",
            dependencies: [
                "UsageCore",
                "UsageBarSnapshot",
                "UsageBarConfig",
                .product(name: "BarSnapshot", package: "bar-kit"),
            ],
            path: "Tests/UsageCoreTests", exclude: ["Fixtures"]
        ),
    ]
)
