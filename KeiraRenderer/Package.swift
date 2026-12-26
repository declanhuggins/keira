// swift-tools-version: 6.0
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
    name: "KeiraRenderer",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "KeiraSceneProvider", targets: ["KeiraSceneProvider"])],
    dependencies: [.package(path: "../Sources")],
    targets: [
        .target(name: "ScenePatterns"),
        .target(name: "SceneInput", dependencies: ["ScenePatterns"]),
        .target(name: "SceneFontRaster"),
        .target(name: "SceneDrawing", dependencies: ["SceneInput", "SceneFontRaster"]),
        .executableTarget(name: "KeiraSceneCheck", dependencies: ["SceneDrawing", "SceneInput"]),
        .executableTarget(name: "KeiraSceneProvider", dependencies: [
            "SceneDrawing", "SceneInput", .product(name: "KeiraFilters", package: "Sources")
        ]),
        .testTarget(name: "SceneInputTests", dependencies: ["SceneInput"]),
        .testTarget(name: "SceneDrawingTests", dependencies: ["SceneDrawing", "SceneInput", "SceneFontRaster"]),
        .testTarget(name: "SceneProviderTests", dependencies: ["KeiraSceneProvider"]),
    ]
)
