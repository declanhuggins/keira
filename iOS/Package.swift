// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "KeiraiOSCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v14),
    ],
    products: [
        .library(name: "KeiraCore", targets: ["KeiraCore"]),
    ],
    targets: [
        .target(
            name: "KeiraCore",
            path: "Sources/Core"
        ),
        .testTarget(
            name: "KeiraCoreTests",
            dependencies: ["KeiraCore"],
            path: "Tests/CoreTests"
        ),
    ]
)
