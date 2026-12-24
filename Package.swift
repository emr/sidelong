// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Sidelong",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Installs updates. An exact version, because it's the code that replaces the app: read its changelog before raising it.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .executableTarget(name: "Sidelong", dependencies: [.product(name: "Sparkle", package: "Sparkle")],
                          path: "Sources/Sidelong",
                          // Where build.sh puts Sparkle.framework in the app.
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "SidelongTests", dependencies: ["Sidelong"]),
    ]
)
