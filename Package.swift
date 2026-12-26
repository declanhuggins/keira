// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Keira",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "Keira", targets: ["Keira"])
    ],
    targets: [
        .target(
            name: "KeiraAudioBridge",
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
            name: "Keira",
            dependencies: ["KeiraAudioBridge", "KeiraWebTransport"],
            resources: [
                .copy("Resources")
            ]
        ),
        .testTarget(
            name: "KeiraTests",
            dependencies: ["Keira"]
        )
    ]
)
