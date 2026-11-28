// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DiskTidy",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "DiskTidy", path: "Sources/DiskTidy")
    ]
)
