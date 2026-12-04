// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "walle",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "walle", targets: ["walle"]),
        .executable(name: "WalleBar", targets: ["WalleBar"]),
        .library(name: "WalleCore", targets: ["WalleCore"]),
    ],
    targets: [
        .target(name: "WalleCore"),
        .executableTarget(name: "walle", dependencies: ["WalleCore"]),
        .executableTarget(name: "WalleBar", dependencies: ["WalleCore"]),
        .testTarget(name: "WalleCoreTests", dependencies: ["WalleCore"]),
    ]
)
