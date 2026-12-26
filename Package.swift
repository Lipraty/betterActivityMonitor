// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BetterActivityMonitor",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "BetterActivityMonitor"),
        .testTarget(name: "BetterActivityMonitorTests", dependencies: ["BetterActivityMonitor"]),
    ]
)
