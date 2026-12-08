// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MactivityMonitor",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        // The arithmetic and parsing behind every reading, kept free of
        // AppKit, IOKit and live system calls so it can be tested. A test
        // target cannot import an executable target, which is the other
        // reason this is a library.
        .target(
            name: "MactivityCore",
            path: "Sources/MactivityCore"),
        .executableTarget(
            name: "MactivityMonitor",
            dependencies: ["MactivityCore"],
            path: "Sources/MactivityMonitor"),
        .testTarget(
            name: "MactivityCoreTests",
            dependencies: ["MactivityCore"],
            path: "Tests/MactivityCoreTests")
    ]
)
