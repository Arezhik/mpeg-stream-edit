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
        .target(name: "PlayerBridge"),
        .testTarget(
            name: "MediaCoreTests",
            dependencies: ["MediaCore", "ProcessRunner"]
        ),
    ]
)
