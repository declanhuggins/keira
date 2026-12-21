import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import Keira

@MainActor
final class LibraryProjectMetadataResolverTests: XCTestCase {
    func testExplicitMacOSSourceHintIsPreserved() async {
        let project = WallpaperProject(
            id: "macos:test",
            directoryURL: URL(fileURLWithPath: "/nonexistent"),
            title: "System Wallpaper",
            kind: .image,
            sourceHint: .macOS
        )
        let metadata = await LibraryProjectMetadataResolver().resolve(
            project: project,
            bundledProjectDirectory: nil
        )
        XCTAssertEqual(metadata.source, .macOS)
    }

    func testCachesUnchangedWallpaperDimensionsAndInvalidatesChangedMedia() async throws {
        try await withTemporaryDirectory { root in
            let wallpaperURL = root.appendingPathComponent("wallpaper.bin")
            try writeUTF8("first", to: wallpaperURL)
            let project = WallpaperProject(
                id: "cached",
                directoryURL: root,
                title: "Cached",
                kind: .video,
                entryURL: wallpaperURL
            )
            let counter = AsyncInvocationCounter()
            let resolver = LibraryProjectMetadataResolver { _ in
                await counter.increment()
                return (1_920, 1_080)
            }

            let first = await resolver.resolve(project: project, bundledProjectDirectory: nil)
            let second = await resolver.resolve(project: project, bundledProjectDirectory: nil)

            XCTAssertEqual(first.dimensionsDescription, "1920 × 1080")
            XCTAssertEqual(second.dimensionsDescription, "1920 × 1080")
            let initialInvocationCount = await counter.value
            XCTAssertEqual(initialInvocationCount, 1)

            try writeUTF8("second payload", to: wallpaperURL)
            _ = await resolver.resolve(project: project, bundledProjectDirectory: nil)
            let changedMediaInvocationCount = await counter.value
            XCTAssertEqual(changedMediaInvocationCount, 2)
        }
    }

    func testUsesWallpaperImageDimensionsInsteadOfPreviewDimensions() async throws {
        try await withTemporaryDirectory { root in
            let projectDirectory = root.appendingPathComponent("42", isDirectory: true)
            try createDirectory(projectDirectory)
            let wallpaperURL = projectDirectory.appendingPathComponent("wallpaper.png")
            let previewURL = projectDirectory.appendingPathComponent("preview.png")
            try writeImage(width: 1_920, height: 1_080, to: wallpaperURL)
            try writeImage(width: 640, height: 360, to: previewURL)
            let project = WallpaperProject(
                id: "42",
                directoryURL: projectDirectory,
                title: "Workshop Image",
                kind: .image,
                entryURL: wallpaperURL,
                previewURL: previewURL,
                workshopID: "42"
            )

            let metadata = await LibraryProjectMetadataResolver().resolve(
                project: project,
                bundledProjectDirectory: nil
            )

            XCTAssertEqual(metadata.source, .workshop)
            XCTAssertEqual(metadata.pixelWidth, 1_920)
            XCTAssertEqual(metadata.pixelHeight, 1_080)
            XCTAssertEqual(metadata.aspectGroup, .widescreen)
            XCTAssertEqual(metadata.resolutionClass, .fullHD)
            XCTAssertNotNil(metadata.localAddedAt)
        }
    }

    func testDoesNotUsePreviewAsResolutionWhenWallpaperIsDynamic() async throws {
        try await withTemporaryDirectory { root in
            let previewURL = root.appendingPathComponent("preview.png")
            try writeImage(width: 3_840, height: 2_160, to: previewURL)
            let project = WallpaperProject(
                id: "web",
                directoryURL: root,
                title: "Dynamic Web Wallpaper",
                kind: .web,
                previewURL: previewURL
            )

            let metadata = await LibraryProjectMetadataResolver().resolve(
                project: project,
                bundledProjectDirectory: nil
            )

            XCTAssertNil(metadata.dimensionsDescription)
            XCTAssertEqual(metadata.resolutionClass, .dynamic)
        }
    }

    func testCarriesSteamSubscriptionDateIntoLibraryMetadata() async throws {
        try await withTemporaryDirectory { root in
            let subscribedAt = Date(timeIntervalSince1970: 1_782_668_842)
            let project = WallpaperProject(
                id: "3718564330",
                directoryURL: root,
                title: "Animated Workshop Preview",
                kind: .scene,
                workshopID: "3718564330"
            )

            let metadata = await LibraryProjectMetadataResolver(
                wallpaperDimensionsProvider: { _ in nil }
            ).resolve(
                project: project,
                bundledProjectDirectory: nil,
                steamItemState: SteamWorkshopItemState(
                    updatedAt: nil,
                    touchedAt: nil,
                    subscribedAt: subscribedAt
                )
            )

            XCTAssertEqual(metadata.source, .workshop)
            XCTAssertEqual(metadata.steamSubscribedAt, subscribedAt)
        }
    }

    func testMarksExactBundledDirectoryAsBundledWithoutGuessingDimensions() async throws {
        try await withTemporaryDirectory { root in
            let project = WallpaperProject(
                id: "bundled",
                directoryURL: root,
                title: "Bundled",
                kind: .web
            )
            let metadata = await LibraryProjectMetadataResolver().resolve(
                project: project,
                bundledProjectDirectory: root
            )

            XCTAssertEqual(metadata.source, .bundled)
            XCTAssertNil(metadata.dimensionsDescription)
            XCTAssertEqual(metadata.resolutionClass, .dynamic)
        }
    }

    func testReadsAuthoredSceneProjectionFromPackage() async throws {
        try await withTemporaryDirectory { root in
            let scene = Data(
                "{\"general\":{\"orthogonalprojection\":{\"width\":3440,\"height\":1440}}}".utf8
            )
            try makePackage(path: "scene.json", payload: scene).write(
                to: root.appendingPathComponent("scene.pkg")
            )
            let project = WallpaperProject(
                id: "scene",
                directoryURL: root,
                title: "Scene",
                kind: .scene
            )

            let metadata = await LibraryProjectMetadataResolver().resolve(
                project: project,
                bundledProjectDirectory: nil
            )

            XCTAssertEqual(metadata.dimensionsDescription, "3440 × 1440")
            XCTAssertEqual(metadata.resolutionClass, .ultrawide3440x1440)
        }
    }

    func testReadsAuthoredGIFSceneProjectionFromManifestSelectedPackage() async throws {
        try await withTemporaryDirectory { root in
            let scene = Data(
                "{\"general\":{\"orthogonalprojection\":{\"width\":2560,\"height\":1440}}}".utf8
            )
            try writeUTF8(
                #"{"title":"GIF Scene","type":"scene","file":"gifscene.json"}"#,
                to: root.appendingPathComponent("project.json")
            )
            try makePackage(path: "gifscene.json", payload: scene).write(
                to: root.appendingPathComponent("gifscene.pkg")
            )
            let project = try ProjectParser().parse(directoryURL: root)

            let metadata = await LibraryProjectMetadataResolver().resolve(
                project: project,
                bundledProjectDirectory: nil
            )

            XCTAssertEqual(metadata.dimensionsDescription, "2560 × 1440")
            XCTAssertEqual(metadata.resolutionClass, .qhd)
        }
    }

    private func writeImage(width: Int, height: Int, to url: URL) throws {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                "public.png" as CFString,
                1,
                nil
              ) else {
            throw XCTSkip("ImageIO could not create a PNG")
        }
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func makePackage(path: String, payload: Data) -> Data {
        var data = Data()
        appendString("PKGV0001", to: &data)
        appendUInt32(1, to: &data)
        appendString(path, to: &data)
        appendUInt32(0, to: &data)
        appendUInt32(UInt32(payload.count), to: &data)
        data.append(payload)
        return data
    }

    private func appendString(_ value: String, to data: inout Data) {
        let bytes = Data(value.utf8)
        appendUInt32(UInt32(bytes.count), to: &data)
        data.append(bytes)
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}

private actor AsyncInvocationCounter {
    private var count = 0

    var value: Int { count }

    func increment() {
        count += 1
    }
}
