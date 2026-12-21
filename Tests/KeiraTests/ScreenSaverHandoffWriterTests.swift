import Foundation
import XCTest
@testable import Keira

final class ScreenSaverHandoffWriterTests: XCTestCase {
    func testWritesVersionedImageAndVideoHandoffsAndClearsThem() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("ScreenSaver/active-wallpaper.json")
            let writer = ScreenSaverHandoffWriter(fileURL: fileURL)
            let imageURL = root.appendingPathComponent("wallpaper.png")
            try writeUTF8("image fixture", to: imageURL)

            try writer.write(kind: .image, sourceURL: imageURL, scaling: .fit)

            let document = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
            )
            XCTAssertEqual(document["schemaVersion"] as? Int, 1)
            XCTAssertEqual(document["kind"] as? String, "image")
            XCTAssertEqual(document["sourcePath"] as? String, imageURL.path)
            XCTAssertEqual(document["scaling"] as? String, "fit")
            XCTAssertNotNil(document["updatedAt"] as? String)
            let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            let directoryAttributes = try FileManager.default.attributesOfItem(
                atPath: fileURL.deletingLastPathComponent().path
            )
            XCTAssertEqual(
                (directoryAttributes[.posixPermissions] as? NSNumber)?.intValue,
                0o700
            )

            try writer.clear()
            XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
            XCTAssertNoThrow(try writer.clear())
        }
    }

    func testRejectsUnsupportedKindsAndRelativeURLs() throws {
        try withTemporaryDirectory { root in
            let writer = ScreenSaverHandoffWriter(fileURL: root.appendingPathComponent("handoff.json"))

            XCTAssertThrowsError(
                try writer.write(
                    kind: .scene,
                    sourceURL: root.appendingPathComponent("scene.pkg"),
                    scaling: .fill
                )
            )
            XCTAssertThrowsError(
                try writer.write(
                    kind: .video,
                    sourceURL: URL(string: "relative.mp4")!,
                    scaling: .fill
                )
            )
        }
    }

    func testSceneUsesAStaticRepresentativeWithoutClaimingNativeScenePlayback() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("handoff.json")
            let previewURL = root.appendingPathComponent("preview.jpg")
            try writeUTF8("preview fixture", to: previewURL)
            let project = WallpaperProject(
                id: "scene",
                directoryURL: root,
                title: "Scene",
                kind: .scene,
                entryURL: root.appendingPathComponent("scene.pkg")
            )

            try ScreenSaverHandoffWriter(fileURL: fileURL).write(
                project: project,
                scaling: .fill,
                representativeImageURL: previewURL
            )

            let document = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
            )
            XCTAssertEqual(document["kind"] as? String, "image")
            XCTAssertNil(document["projectKind"])
            XCTAssertEqual(document["sourcePath"] as? String, previewURL.path)
        }
    }

    func testVideoHandoffCarriesValidatedAuthoredPreviewFallback() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("handoff.json")
            let videoURL = root.appendingPathComponent("wallpaper.wmv")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("unsupported video fixture", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)
            let project = WallpaperProject(
                id: "video-fallback",
                directoryURL: root,
                title: "Video Fallback",
                kind: .video,
                entryURL: videoURL,
                previewURL: previewURL
            )

            try ScreenSaverHandoffWriter(fileURL: fileURL).write(
                project: project,
                scaling: .fill
            )

            let document = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
            )
            XCTAssertEqual(document["kind"] as? String, "video")
            XCTAssertEqual(document["sourcePath"] as? String, videoURL.path)
            XCTAssertEqual(document["fallbackSourcePath"] as? String, previewURL.path)
        }
    }

    func testVideoHandoffPrefersFullResolutionRepresentativeOverAuthoredPreview() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("handoff.json")
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            let representativeURL = root.appendingPathComponent("extracted-full-resolution.png")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("video fixture", to: videoURL)
            try Self.tinyPNGData().write(to: representativeURL)
            try Self.tinyPNGData().write(to: previewURL)
            let project = WallpaperProject(
                id: "video-full-resolution-fallback",
                directoryURL: root,
                title: "Video Full Resolution Fallback",
                kind: .video,
                entryURL: videoURL,
                previewURL: previewURL
            )

            try ScreenSaverHandoffWriter(fileURL: fileURL).write(
                project: project,
                scaling: .fill,
                representativeImageURL: representativeURL
            )

            let document = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
            )
            XCTAssertEqual(document["kind"] as? String, "video")
            XCTAssertEqual(document["sourcePath"] as? String, videoURL.path)
            XCTAssertEqual(document["fallbackSourcePath"] as? String, representativeURL.path)
        }
    }

    func testVideoHandoffUsesAuthoredPreviewWhenRepresentativeIsUndecodable() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("handoff.json")
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            let representativeURL = root.appendingPathComponent("broken-frame.png")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("video fixture", to: videoURL)
            try writeUTF8("not an image", to: representativeURL)
            try Self.tinyPNGData().write(to: previewURL)
            let project = WallpaperProject(
                id: "video-preview-fallback",
                directoryURL: root,
                title: "Video Preview Fallback",
                kind: .video,
                entryURL: videoURL,
                previewURL: previewURL
            )

            try ScreenSaverHandoffWriter(fileURL: fileURL).write(
                project: project,
                scaling: .fill,
                representativeImageURL: representativeURL
            )

            let document = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
            )
            XCTAssertEqual(document["fallbackSourcePath"] as? String, previewURL.path)
        }
    }

    func testRemoteAppleVideoUsesLocalPreviewForSecureScreenSaverHandoff() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("handoff.json")
            let previewURL = root.appendingPathComponent("preview.png")
            try Self.tinyPNGData().write(to: previewURL)
            let project = WallpaperProject(
                id: "macos-aerial",
                directoryURL: root,
                title: "macOS Aerial",
                kind: .video,
                entryURL: URL(
                    string: "https://sylvan.apple.com/itunes-assets/Aerials126/Aerial.mov"
                ),
                previewURL: previewURL,
                sourceHint: .macOS
            )

            try ScreenSaverHandoffWriter(fileURL: fileURL).write(
                project: project,
                scaling: .fill
            )

            let document = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
            )
            XCTAssertEqual(document["kind"] as? String, "image")
            XCTAssertEqual(document["sourcePath"] as? String, previewURL.path)
            XCTAssertNil(document["fallbackSourcePath"])
        }
    }

    func testVideoHandoffOmitsUndecodablePreviewFallback() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("handoff.json")
            let videoURL = root.appendingPathComponent("wallpaper.wmv")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("unsupported video fixture", to: videoURL)
            try writeUTF8("not an image", to: previewURL)
            let project = WallpaperProject(
                id: "video-no-fallback",
                directoryURL: root,
                title: "Video No Fallback",
                kind: .video,
                entryURL: videoURL,
                previewURL: previewURL
            )

            try ScreenSaverHandoffWriter(fileURL: fileURL).write(
                project: project,
                scaling: .fill
            )

            let document = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
            )
            XCTAssertNil(document["fallbackSourcePath"])
        }
    }

    func testRejectsSymlinkedSources() throws {
        try withTemporaryDirectory { root in
            let targetURL = root.appendingPathComponent("target.png")
            let symlinkURL = root.appendingPathComponent("link.png")
            try writeUTF8("fixture", to: targetURL)
            try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)

            XCTAssertThrowsError(
                try ScreenSaverHandoffWriter(
                    fileURL: root.appendingPathComponent("handoff.json")
                ).write(kind: .image, sourceURL: symlinkURL, scaling: .fill)
            )
        }
    }

    func testClearRemovesCanonicalAndLegacyFallbackHandoffs() throws {
        try withTemporaryDirectory { root in
            let canonicalURL = root.appendingPathComponent("current/Keira/active-wallpaper.json")
            let legacyURL = root.appendingPathComponent("KEIRA/active-wallpaper.json")
            try writeUTF8("canonical", to: canonicalURL)
            try writeUTF8("legacy", to: legacyURL)

            try ScreenSaverHandoffWriter(
                fileURL: canonicalURL,
                fallbackFileURL: legacyURL
            ).clear()

            XCTAssertFalse(FileManager.default.fileExists(atPath: canonicalURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        }
    }

    private static func tinyPNGData() throws -> Data {
        try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
    }
}
