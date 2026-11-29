// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DiskTidy",
    platforms: [.macOS("15.0")],
    products: [
        .executable(name: "DiskTidy", targets: ["DiskTidy"]),
        // Not "disktidy": that collides with "DiskTidy" on a case-insensitive filesystem.
        .executable(name: "disktidy-cli", targets: ["DiskTidyCLI"]),
    ],
    targets: [
        .target(name: "DiskTidyCore", path: "Sources/DiskTidyCore"),
        .executableTarget(name: "DiskTidy", dependencies: ["DiskTidyCore"], path: "Sources/DiskTidy"),
        .executableTarget(name: "DiskTidyCLI", dependencies: ["DiskTidyCore"], path: "Sources/DiskTidyCLI"),
        .testTarget(name: "DiskTidyCoreTests", dependencies: ["DiskTidyCore"], path: "Tests/DiskTidyCoreTests"),
    ]
)
