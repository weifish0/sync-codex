// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "sync-codex",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .executable(name: "sync-codex", targets: ["SyncCodexCLI"]),
        .library(name: "SyncCodexCore", targets: ["SyncCodexCore"]),
    ],
    targets: [
        .target(
            name: "SyncCodexCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "SyncCodexCLI",
            dependencies: ["SyncCodexCore"]
        ),
        .testTarget(
            name: "SyncCodexCoreTests",
            dependencies: ["SyncCodexCore"]
        ),
    ]
)
