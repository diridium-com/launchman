// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "launchman",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "LaunchdKit"),
        .executableTarget(name: "launchman", dependencies: ["LaunchdKit"]),
        .testTarget(
            name: "LaunchdKitTests",
            dependencies: ["LaunchdKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
