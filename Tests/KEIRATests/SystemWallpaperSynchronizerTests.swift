import AppKit
import Foundation
import XCTest
@testable import KEIRA

@MainActor
final class SystemWallpaperSynchronizerTests: XCTestCase {
    private final class DesktopApplyRecorder: @unchecked Sendable {
        var imageURL: URL?
        var scaling: WallpaperScaling?
    }

    func testImageUsesOriginalAndSyncAppliesIt() async throws {
        try await withTemporaryDirectory { root in
            let imageURL = root.appendingPathComponent("wallpaper.png")
            try Self.writeTinyPNG(to: imageURL)
            let project = WallpaperProject(
                id: "picture",
                directoryURL: root,
                title: "Picture",
                kind: .image,
                entryURL: imageURL
            )
            let recorder = DesktopApplyRecorder()
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { url, scaling in
                    recorder.imageURL = url
                    recorder.scaling = scaling
                }
            )

            let result = try await synchronizer.sync(project: project, scaling: .fit)

            XCTAssertEqual(result, imageURL)
            XCTAssertEqual(recorder.imageURL, imageURL)
            XCTAssertEqual(recorder.scaling, .fit)
        }
    }

    func testPreparingBackupCopiesExactImageWithoutApplyingDesktopWallpaper() async throws {
        try await withTemporaryDirectory { root in
            let sourceURL = root.appendingPathComponent("wallpaper.png")
            try Self.writeTinyPNG(to: sourceURL)
            let originalData = try Data(contentsOf: sourceURL)
            let recorder = DesktopApplyRecorder()
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { url, scaling in
                    recorder.imageURL = url
                    recorder.scaling = scaling
                }
            )

            let backupURL = try await synchronizer.prepareBackupImage(from: sourceURL)
            let originalFileNumber = try XCTUnwrap(
                FileManager.default.attributesOfItem(atPath: backupURL.path)[.systemFileNumber]
                    as? NSNumber
            )
            let repeatedURL = try await synchronizer.prepareBackupImage(from: sourceURL)
            let repeatedFileNumber = try XCTUnwrap(
                FileManager.default.attributesOfItem(atPath: repeatedURL.path)[.systemFileNumber]
                    as? NSNumber
            )

            XCTAssertEqual(backupURL.lastPathComponent, "backup-current.png")
            XCTAssertEqual(repeatedURL, backupURL)
            XCTAssertEqual(repeatedFileNumber, originalFileNumber)
            XCTAssertEqual(try Data(contentsOf: backupURL), originalData)
            XCTAssertNil(recorder.imageURL)
            try FileManager.default.removeItem(at: sourceURL)
            XCTAssertEqual(try Data(contentsOf: backupURL), originalData)
        }
    }

    func testInvalidBackupReplacementLeavesLastKnownGoodImage() async throws {
        try await withTemporaryDirectory { root in
            let validURL = root.appendingPathComponent("valid.png")
            let invalidURL = root.appendingPathComponent("invalid.png")
            try Self.writeTinyPNG(to: validURL)
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { _, _ in }
            )
            let backupURL = try await synchronizer.prepareBackupImage(from: validURL)
            let originalData = try Data(contentsOf: backupURL)
            try writeUTF8("not an image", to: invalidURL)

            do {
                _ = try await synchronizer.prepareBackupImage(from: invalidURL)
                XCTFail("Expected an unreadable image error")
            } catch {
                // The previous committed backup must remain intact.
            }

            XCTAssertEqual(try Data(contentsOf: backupURL), originalData)
        }
    }

    func testPreparedBackupCanRecoverDesktopAfterOriginalDisappears() async throws {
        try await withTemporaryDirectory { root in
            let sourceURL = root.appendingPathComponent("wallpaper.png")
            try Self.writeTinyPNG(to: sourceURL)
            let recorder = DesktopApplyRecorder()
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { url, scaling in
                    recorder.imageURL = url
                    recorder.scaling = scaling
                }
            )
            let backupURL = try await synchronizer.prepareBackupImage(from: sourceURL)
            try FileManager.default.removeItem(at: sourceURL)

            let restoredURL = try await synchronizer.restorePreparedBackup(scaling: .fill)

            XCTAssertEqual(restoredURL, backupURL)
            XCTAssertEqual(recorder.imageURL, backupURL)
            XCTAssertEqual(recorder.scaling, .fill)
        }
    }

    func testVideoUsesInjectedFrameExtractorAndCachesResult() async throws {
        try await withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            try writeUTF8("video fixture", to: videoURL)
            let project = WallpaperProject(
                id: "video",
                directoryURL: root,
                title: "Video",
                kind: .video,
                entryURL: videoURL
            )
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { _, _ in },
                videoFrameExtractor: { _, outputURL in
                    try Self.writeTinyPNG(to: outputURL)
                }
            )

            let result = try await synchronizer.representativeImageURL(for: project)

            XCTAssertNotEqual(result, videoURL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: result.path))
            XCTAssertEqual(result.pathExtension, "jpg")
        }
    }

    func testUnplayableVideoUsesValidatedFullQualityPreview() async throws {
        try await withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("unsupported.wmv")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("unsupported video fixture", to: videoURL)
            try Self.writeTinyPNG(to: previewURL)
            let project = WallpaperProject(
                id: "unsupported-video",
                directoryURL: root,
                title: "Unsupported Video",
                kind: .video,
                entryURL: videoURL,
                previewURL: previewURL
            )
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { _, _ in },
                videoFrameExtractor: { _, _ in
                    throw CocoaError(.fileReadCorruptFile)
                }
            )

            let result = try await synchronizer.representativeImageURL(for: project)

            XCTAssertEqual(result, previewURL)
        }
    }

    func testVideoFrameExtractionDeadlineFallsBackWithoutHangingApply() async throws {
        try await withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("slow.mp4")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("video fixture", to: videoURL)
            try Self.writeTinyPNG(to: previewURL)
            let project = WallpaperProject(
                id: "slow-video",
                directoryURL: root,
                title: "Slow Video",
                kind: .video,
                entryURL: videoURL,
                previewURL: previewURL
            )
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { _, _ in },
                videoFrameExtractor: { _, _ in
                    await withCheckedContinuation { continuation in
                        Task.detached {
                            try? await Task.sleep(for: .seconds(1))
                            continuation.resume()
                        }
                    }
                },
                videoFrameExtractionTimeout: .milliseconds(20)
            )
            let startedAt = Date()

            let result = try await synchronizer.representativeImageURL(for: project)

            XCTAssertEqual(result, previewURL)
            XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.5)
            let transientOutputs = try FileManager.default.contentsOfDirectory(
                at: root.appendingPathComponent("Cache"),
                includingPropertiesForKeys: nil
            ).filter { $0.lastPathComponent.hasPrefix(".video-frame-") }
            XCTAssertTrue(transientOutputs.isEmpty)
        }
    }

    func testUnplayableVideoDoesNotUseTruncatedPreviewContainer() async throws {
        try await withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("unsupported.wmv")
            let previewURL = root.appendingPathComponent("truncated.png")
            try writeUTF8("unsupported video fixture", to: videoURL)
            let validPNG = try Self.tinyPNGData()
            try validPNG.prefix(12).write(to: previewURL)
            let project = WallpaperProject(
                id: "unsupported-video",
                directoryURL: root,
                title: "Unsupported Video",
                kind: .video,
                entryURL: videoURL,
                previewURL: previewURL
            )
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { _, _ in },
                videoFrameExtractor: { _, _ in
                    throw CocoaError(.fileReadCorruptFile)
                }
            )

            do {
                _ = try await synchronizer.representativeImageURL(for: project)
                XCTFail("An unplayable video unexpectedly used a truncated preview")
            } catch {
                // The original frame-extraction failure is retained when no
                // fully decodable authored preview is available.
            }
        }
    }

    func testSceneUsesAuthoredPreviewAndGeneratesFallbackWhenAbsent() async throws {
        try await withTemporaryDirectory { root in
            let previewURL = root.appendingPathComponent("preview.jpg")
            try Self.writeTinyPNG(to: previewURL)
            let withPreview = WallpaperProject(
                id: "scene-preview",
                directoryURL: root,
                title: "Scene",
                kind: .scene,
                previewURL: previewURL
            )
            let withoutPreview = WallpaperProject(
                id: "web-fallback",
                directoryURL: root,
                title: "Web",
                kind: .web
            )
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { _, _ in }
            )

            let authoredPreviewURL = try await synchronizer.representativeImageURL(
                for: withPreview
            )
            XCTAssertEqual(authoredPreviewURL, previewURL)
            let fallbackURL = try await synchronizer.representativeImageURL(for: withoutPreview)
            XCTAssertTrue(FileManager.default.fileExists(atPath: fallbackURL.path))
            XCTAssertTrue(fallbackURL.lastPathComponent.hasPrefix("fallback-"))
        }
    }

    func testApplicationProjectsAreNotPublishedAsSystemWallpaper() async throws {
        try await withTemporaryDirectory { root in
            let project = WallpaperProject(
                id: "app",
                directoryURL: root,
                title: "Application",
                kind: .application
            )
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { _, _ in }
            )

            do {
                _ = try await synchronizer.representativeImageURL(for: project)
                XCTFail("Application project unexpectedly produced a system wallpaper")
            } catch let error as SystemWallpaperSynchronizationError {
                guard case .unsupportedKind(.application) = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
    }

    func testRendererSnapshotReplacesStableFullQualityFallbackAndCanBeSynchronized() async throws {
        try await withTemporaryDirectory { root in
            let cache = root.appendingPathComponent("Cache")
            let recorder = DesktopApplyRecorder()
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: cache,
                desktopImageApplier: { url, scaling in
                    recorder.imageURL = url
                    recorder.scaling = scaling
                }
            )
            let first = try Self.tinyPNGData()
            let imageURL = try await synchronizer.storeRenderedSnapshot(
                first,
                projectID: "web-project"
            )
            let lowResolutionPreviewURL = root.appendingPathComponent("preview.png")
            try Self.writeTinyPNG(to: lowResolutionPreviewURL)
            let project = WallpaperProject(
                id: "web-project",
                directoryURL: root,
                title: "Web",
                kind: .web,
                previewURL: lowResolutionPreviewURL
            )

            try await synchronizer.sync(imageURL: imageURL, scaling: .fill)
            let laterRepresentative = try await synchronizer.representativeImageURL(
                for: project
            )

            XCTAssertTrue(FileManager.default.fileExists(atPath: imageURL.path))
            XCTAssertEqual(
                laterRepresentative,
                imageURL,
                "a later capture failure must reuse the stable rendered frame before the authored preview"
            )
            XCTAssertEqual(recorder.imageURL, imageURL)
            XCTAssertEqual(recorder.scaling, .fill)
        }
    }

    func testRendererSnapshotRejectsInvalidDataWithoutReplacingLastKnownGoodFrame() async throws {
        try await withTemporaryDirectory { root in
            let synchronizer = SystemWallpaperSynchronizer(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                desktopImageApplier: { _, _ in }
            )
            let original = try Self.tinyPNGData()
            let imageURL = try await synchronizer.storeRenderedSnapshot(
                original,
                projectID: "web-project"
            )

            do {
                _ = try await synchronizer.storeRenderedSnapshot(
                    Data("not an image".utf8),
                    projectID: "web-project"
                )
                XCTFail("Invalid snapshot data unexpectedly replaced the fallback")
            } catch let error as SystemWallpaperSynchronizationError {
                guard case .unreadableSnapshot = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }

            XCTAssertEqual(try Data(contentsOf: imageURL), original)
        }
    }

    func testRenderedSnapshotURLIsStableAndFilesystemSafe() throws {
        try withTemporaryDirectory { root in
            let cache = root.appendingPathComponent("Cache", isDirectory: true)

            let first = SystemWallpaperSynchronizer.renderedSnapshotURL(
                projectID: "scene-project",
                cacheDirectoryURL: cache
            )
            let second = SystemWallpaperSynchronizer.renderedSnapshotURL(
                projectID: "scene-project",
                cacheDirectoryURL: cache
            )
            let traversal = SystemWallpaperSynchronizer.renderedSnapshotURL(
                projectID: "../outside",
                cacheDirectoryURL: cache
            )

            XCTAssertEqual(first, second)
            XCTAssertEqual(first.lastPathComponent, "rendered-ad337799fa0ed8eb.png")
            XCTAssertEqual(first.deletingLastPathComponent(), cache.standardizedFileURL)
            XCTAssertEqual(traversal.deletingLastPathComponent(), cache.standardizedFileURL)
            XCTAssertFalse(traversal.lastPathComponent.contains(".."))
        }
    }

    func testRetinaDisplayModeUsesPhysicalPixels() {
        let resolved = SystemWallpaperSynchronizer.resolvedDisplayPixelSize(
            displayModePixelSize: CGSize(width: 3_600, height: 2_338),
            screenFrameSize: CGSize(width: 1_800, height: 1_169),
            backingScaleFactor: 2,
            logicalDisplayPixelSize: CGSize(width: 1_800, height: 1_169)
        )

        XCTAssertEqual(resolved, CGSize(width: 3_600, height: 2_338))
    }

    func testDisplayPixelSizeFallsBackToScaledFrameThenBoundedLogicalSize() {
        let scaledFrame = SystemWallpaperSynchronizer.resolvedDisplayPixelSize(
            displayModePixelSize: nil,
            screenFrameSize: CGSize(width: 1_800, height: 1_169),
            backingScaleFactor: 2,
            logicalDisplayPixelSize: CGSize(width: 1_800, height: 1_169)
        )
        XCTAssertEqual(scaledFrame, CGSize(width: 3_600, height: 2_338))

        let logicalFallback = SystemWallpaperSynchronizer.resolvedDisplayPixelSize(
            displayModePixelSize: CGSize(width: 100_000, height: 100_000),
            screenFrameSize: .zero,
            backingScaleFactor: .infinity,
            logicalDisplayPixelSize: CGSize(width: 2_560, height: 1_440)
        )
        XCTAssertEqual(logicalFallback, CGSize(width: 2_560, height: 1_440))

        let finalFallback = SystemWallpaperSynchronizer.resolvedDisplayPixelSize(
            displayModePixelSize: nil,
            screenFrameSize: .zero,
            backingScaleFactor: 2,
            logicalDisplayPixelSize: nil
        )
        XCTAssertEqual(finalFallback, CGSize(width: 1, height: 1))
    }

    func testCachePruningBoundsManagedOutputsAndPreservesProtectedFiles() throws {
        try withTemporaryDirectory { root in
            let cache = root.appendingPathComponent("Cache", isDirectory: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let current = try Self.writeCacheFixture(
                named: "desktop-current.png",
                byteCount: 8,
                modificationTime: 1,
                in: cache
            )
            let oldestUnprotected = try Self.writeCacheFixture(
                named: "video-old.jpg",
                byteCount: 8,
                modificationTime: 2,
                in: cache
            )
            let newerUnprotected = try Self.writeCacheFixture(
                named: "fallback-new.jpg",
                byteCount: 8,
                modificationTime: 3,
                in: cache
            )
            let justWritten = try Self.writeCacheFixture(
                named: "rendered-new.png",
                byteCount: 8,
                modificationTime: 4,
                in: cache
            )
            let stableBackup = try Self.writeCacheFixture(
                named: "backup-current.png",
                byteCount: 128,
                modificationTime: 0,
                in: cache
            )
            let unrelated = try Self.writeCacheFixture(
                named: "user-notes.txt",
                byteCount: 128,
                modificationTime: 0,
                in: cache
            )

            try SystemWallpaperSynchronizer.pruneCacheDirectory(
                cache,
                preserving: [current, justWritten],
                maximumFileCount: 2,
                maximumByteCount: 16
            )

            XCTAssertTrue(FileManager.default.fileExists(atPath: current.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: justWritten.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stableBackup.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: oldestUnprotected.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: newerUnprotected.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        }
    }

    func testCachePruningRemovesOnlyStaleUnprotectedRendererHandoffs() throws {
        try withTemporaryDirectory { root in
            let cache = root.appendingPathComponent("Cache", isDirectory: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let stale = try Self.writeCacheFixture(
                named: ".scene-first-frame-01234567-89AB-CDEF-0123-456789ABCDEF.png",
                byteCount: 8,
                modificationTime: 1,
                in: cache
            )
            let protected = try Self.writeCacheFixture(
                named: ".scene-first-frame-11111111-2222-3333-4444-555555555555.png",
                byteCount: 8,
                modificationTime: 1,
                in: cache
            )
            let unrelatedHiddenFile = try Self.writeCacheFixture(
                named: ".scene-first-frame-not-a-uuid.png",
                byteCount: 8,
                modificationTime: 1,
                in: cache
            )
            let staleVideoFrame = try Self.writeCacheFixture(
                named: ".video-frame-AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE.jpg",
                byteCount: 8,
                modificationTime: 1,
                in: cache
            )

            try SystemWallpaperSynchronizer.pruneCacheDirectory(
                cache,
                preserving: [protected],
                maximumFileCount: 100,
                maximumByteCount: 1_024
            )

            XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: staleVideoFrame.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: protected.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: unrelatedHiddenFile.path))
        }
    }

    func testDesktopImageOptionsPreserveFillAndFitClippingSemantics() {
        let fill = SystemWallpaperSynchronizer.desktopImageOptions(for: .fill)
        let fit = SystemWallpaperSynchronizer.desktopImageOptions(for: .fit)
        let free = SystemWallpaperSynchronizer.desktopImageOptions(for: .free)

        XCTAssertEqual(fill[.allowClipping] as? Bool, true)
        XCTAssertEqual(fit[.allowClipping] as? Bool, false)
        XCTAssertEqual(free[.allowClipping] as? Bool, false)
        XCTAssertEqual(
            (fill[.imageScaling] as? NSNumber)?.intValue,
            Int(NSImageScaling.scaleProportionallyUpOrDown.rawValue)
        )
        XCTAssertEqual(
            (fit[.imageScaling] as? NSNumber)?.intValue,
            Int(NSImageScaling.scaleProportionallyUpOrDown.rawValue)
        )
    }

    func testNativePixelCompositionMatchesLiveRendererScalingGeometry() {
        let source = CGSize(width: 1_920, height: 1_080)
        let squareTarget = CGSize(width: 1_000, height: 1_000)

        XCTAssertEqual(
            SystemWallpaperSynchronizer.destinationRect(
                sourceSize: source,
                targetSize: squareTarget,
                scaling: .stretch
            ),
            CGRect(origin: .zero, size: squareTarget)
        )

        let fit = SystemWallpaperSynchronizer.destinationRect(
            sourceSize: source,
            targetSize: squareTarget,
            scaling: .fit
        )
        XCTAssertEqual(fit.minX, 0, accuracy: 0.001)
        XCTAssertEqual(fit.width, 1_000, accuracy: 0.001)
        XCTAssertEqual(fit.height, 562.5, accuracy: 0.001)
        XCTAssertEqual(fit.minY, 218.75, accuracy: 0.001)

        let free = SystemWallpaperSynchronizer.destinationRect(
            sourceSize: source,
            targetSize: squareTarget,
            scaling: .free
        )
        XCTAssertEqual(free, fit)

        let fill = SystemWallpaperSynchronizer.destinationRect(
            sourceSize: source,
            targetSize: squareTarget,
            scaling: .fill
        )
        XCTAssertEqual(fill.minX, -388.888, accuracy: 0.001)
        XCTAssertEqual(fill.minY, 0, accuracy: 0.001)
        XCTAssertEqual(fill.width, 1_777.777, accuracy: 0.001)
        XCTAssertEqual(fill.height, 1_000, accuracy: 0.001)

        let center = SystemWallpaperSynchronizer.destinationRect(
            sourceSize: source,
            targetSize: squareTarget,
            scaling: .center
        )
        XCTAssertEqual(center.origin.x, -460, accuracy: 0.001)
        XCTAssertEqual(center.origin.y, -40, accuracy: 0.001)
        XCTAssertEqual(center.size, source)
    }

    private nonisolated static func writeTinyPNG(to url: URL) throws {
        let data = try tinyPNGData()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
    }

    private nonisolated static func tinyPNGData() throws -> Data {
        try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
    }

    private nonisolated static func writeCacheFixture(
        named name: String,
        byteCount: Int,
        modificationTime: TimeInterval,
        in directory: URL
    ) throws -> URL {
        let url = directory.appendingPathComponent(name, isDirectory: false)
        try Data(repeating: 0x41, count: byteCount).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: modificationTime)],
            ofItemAtPath: url.path
        )
        return url
    }
}
