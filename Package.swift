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
    dependencies: [
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.5.7")
    ],
    targets: [
        .target(
            name: "KeiraSteamArchive",
            linkerSettings: [.linkedLibrary("archive")]
        ),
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
            dependencies: [
                "KeiraAudioBridge", "KeiraWebTransport", "KeiraSteamArchive",
                .product(name: "libzstd", package: "zstd")
            ],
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
