// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MediaManager",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "MediaManagerCore", targets: ["MediaManagerCore"]),
        .executable(name: "MediaManagerApp", targets: ["MediaManagerApp"]),
        .executable(name: "mediamanager", targets: ["MediaManagerCLI"])
    ],
    targets: [
        .target(
            name: "MediaManagerCore",
            dependencies: [],
            path: "Sources/MediaManagerCore"
        ),
        .executableTarget(
            name: "MediaManagerApp",
            dependencies: ["MediaManagerCore"],
            path: "Sources/MediaManagerApp",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "MediaManagerCLI",
            dependencies: ["MediaManagerCore"],
            path: "Sources/MediaManagerCLI"
        ),
        .testTarget(
            name: "MediaManagerCoreTests",
            dependencies: ["MediaManagerCore"],
            path: "Tests/MediaManagerCoreTests"
        )
    ]
)
