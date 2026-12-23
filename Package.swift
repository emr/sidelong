// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Sidelong",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Sidelong", path: "Sources/Sidelong"),
        .testTarget(name: "SidelongTests", dependencies: ["Sidelong"]),
    ]
)
