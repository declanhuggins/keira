// swift-tools-version: 6.0
// SPDX-License-Identifier: MIT
import PackageDescription

// Build only the shared color pipeline for the standalone renderer. The host
// and extension continue to compile these same files into their own targets.
let package = Package(
    name: "KeiraShared",
    platforms: [.macOS(.v14)],
    products: [.library(name: "KeiraFilters", targets: ["KeiraFilters"])],
    targets: [.target(name: "KeiraFilters", path: "KEIRA/Filters")]
)
