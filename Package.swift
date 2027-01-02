// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StreamclipModern",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MediaCore", targets: ["MediaCore"]),
        .library(name: "ProcessRunner", targets: ["ProcessRunner"]),
        .library(name: "PlayerBridge", targets: ["PlayerBridge"]),
    ],
    targets: [
        .target(name: "MediaCore"),
        .target(name: "ProcessRunner", dependencies: ["MediaCore"]),
        .target(
            name: "CMPV",
            path: "Sources/CMPV",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("dl", .when(platforms: [.linux])),
            ]
        ),
        .target(name: "PlayerBridge", dependencies: ["CMPV", "MediaCore", "ProcessRunner"]),
        .testTarget(
            name: "MediaCoreTests",
            dependencies: ["MediaCore", "ProcessRunner"]
        ),
        .testTarget(
            name: "ProcessRunnerTests",
            dependencies: ["MediaCore", "ProcessRunner"]
        ),
        .testTarget(
            name: "PlayerBridgeTests",
            dependencies: ["PlayerBridge", "CMPV", "MediaCore", "ProcessRunner"]
        ),
    ]
)
