// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "KEIRA",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "KEIRA", targets: ["KEIRA"])
    ],
    targets: [
        .target(
            name: "KEIRAAudioBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreAudio"),
            ]
        ),
        .target(
            name: "KeiraWebTransport",
            linkerSettings: [.linkedLibrary("curl")]
        ),
        .executableTarget(
            name: "KEIRA",
            dependencies: ["KEIRAAudioBridge", "KeiraWebTransport"],
            resources: [
                .copy("Resources")
            ]
        ),
        .testTarget(
            name: "KEIRATests",
            dependencies: ["KEIRA"]
        )
    ]
)
