// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "KEIRAiOSCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v14),
    ],
    products: [
        .library(name: "KEIRACore", targets: ["KEIRACore"]),
    ],
    targets: [
        .target(
            name: "KEIRACore",
            path: "Sources/Core"
        ),
        .testTarget(
            name: "KEIRACoreTests",
            dependencies: ["KEIRACore"],
            path: "Tests/CoreTests"
        ),
    ]
)
