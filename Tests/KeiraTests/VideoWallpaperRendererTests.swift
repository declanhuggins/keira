import Foundation
import AVFoundation
import CoreVideo
import XCTest
@testable import Keira

@MainActor
final class VideoWallpaperRendererTests: XCTestCase {
    func testLocalVideoImportPublishesOnePlayableProjectWithAThumbnail() async throws {
        try await withTemporaryDirectory { root in
            let paths = KeiraFileSystemPaths(homeDirectory: root.resolvingSymlinksInPath())
            let source = paths.homeDirectory.appendingPathComponent("Moving colors.mov")
            try await Self.writeMovie(to: source)
            let data = try Data(contentsOf: source)
            let importer = LocalVideoImport(paths: paths, playback: LocalVideoPlayback(paths: paths))
            let installed = try await importer.install(source, rating: .questionable)
            XCTAssertTrue(installed)
            let duplicate = try await importer.install(source, rating: .questionable)
            XCTAssertFalse(duplicate)
            let result = LibraryScanner().scan(workshopContentDirectories: [], customRoots: [paths.importedWallpapersRoot],
                                               bundledProjectDirectory: nil)
            XCTAssertEqual(result.projects.count, 1)
            let movie = try XCTUnwrap(result.projects.first)
            XCTAssertEqual(movie.kind, .video)
            XCTAssertEqual(movie.contentRating, .questionable)
            XCTAssertTrue(movie.canApply)
            XCTAssertEqual(movie.title, "Moving colors")
            XCTAssertNotNil(movie.previewURL)
            XCTAssertEqual(try Data(contentsOf: source), data)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(movie.entryURL)), data)
        }
    }

    func testMatroskaInputRequiresALocalBoundedRegularFileAndEBMLHeader() throws {
        try withTemporaryDirectory { root in
            let path = root.resolvingSymlinksInPath().appendingPathComponent("sample.webm")
            let link = root.resolvingSymlinksInPath().appendingPathComponent("alias.mkv")
            try writeUTF8("#EXTM3U\nhttps://invalid.example/stream", to: path)
            XCTAssertThrowsError(try LocalVideoPlayback.openMovie(path))
            XCTAssertThrowsError(try LocalVideoPlayback.openMovie(URL(string: "https://invalid.example/file.webm")!))
            let header = Data([0x1A, 0x45, 0xDF, 0xA3])
            try header.write(to: path)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
            XCTAssertThrowsError(try LocalVideoPlayback.openMovie(link))
            let input = try LocalVideoPlayback.openMovie(path)
            defer { try? input.close() }
            XCTAssertEqual(try input.read(upToCount: 4), header)
            let key = try LocalVideoPlayback.cacheKey(path, input: input)
            try (header + Data([1])).write(to: path, options: .atomic)
            let next = try LocalVideoPlayback.openMovie(path)
            defer { try? next.close() }
            XCTAssertNotEqual(key, try LocalVideoPlayback.cacheKey(path, input: next))
            let arguments = LocalVideoPlayback.arguments(for: .matroska)
            XCTAssertEqual(arguments[try XCTUnwrap(arguments.firstIndex(of: "-protocol_whitelist")) + 1], "pipe")
            XCTAssertEqual(arguments[try XCTUnwrap(arguments.firstIndex(of: "-i")) + 1], "pipe:0")
            XCTAssertTrue(LocalVideoPlayback.profile.contains("(deny default)"))
            XCTAssertFalse(LocalVideoPlayback.profile.contains("allow network"))
        }
    }

    func testFFmpegSelectionRejectsScriptsLinksAndReplacementAfterConsent() throws {
        try withTemporaryDirectory { root in
            let directory = root.resolvingSymlinksInPath()
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let source = directory.appendingPathComponent("ffmpeg")
            let binary = URL(fileURLWithPath: "/usr/bin/true")
            let manager = FileManager.default
            try manager.createSymbolicLink(at: source, withDestinationURL: binary)
            XCTAssertThrowsError(try FFmpegSelection(validating: source))
            try manager.removeItem(at: source)
            try writeUTF8("#!/bin/sh\nexit 0", to: source)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: source.path)
            XCTAssertThrowsError(try FFmpegSelection(validating: source))
            try manager.removeItem(at: source)
            try manager.copyItem(at: binary, to: source)
            let selection = try FFmpegSelection(validating: source)
            XCTAssertNil(FFmpegSelection.saved(in: defaults))
            try selection.save(in: defaults)
            let saved = try XCTUnwrap(FFmpegSelection.saved(in: defaults))
            let stage = directory.appendingPathComponent("stage")
            try LocalVideoPlayback.prepareDirectory(stage)
            let verified = try saved.stage(in: stage)
            try manager.removeItem(at: source)
            try manager.copyItem(at: URL(fileURLWithPath: "/usr/bin/false"), to: source)
            XCTAssertEqual(try Data(contentsOf: verified), try Data(contentsOf: binary))
            let second = directory.appendingPathComponent("second")
            try LocalVideoPlayback.prepareDirectory(second)
            XCTAssertThrowsError(try saved.stage(in: second))
            FFmpegSelection.clear(in: defaults)
            XCTAssertNil(FFmpegSelection.saved(in: defaults))
        }
    }

    func testWMVRequiresAnASFHeaderAndOnlySelectsTheLocalPipeDemuxer() throws {
        XCTAssertTrue(LocalVideoImport.extensions.contains("wmv"))
        try withTemporaryDirectory { root in
            let url = root.resolvingSymlinksInPath().appendingPathComponent("movie.WMV")
            let container = try XCTUnwrap(LocalVideoPlayback.Container(extension: url.pathExtension))
            XCTAssertEqual(container, .asf)
            XCTAssertNil(LocalVideoPlayback.Container(extension: "m3u8"))
            for data in [LocalVideoPlayback.Container.matroska.signature, Data(container.signature.dropLast()),
                         Data("https://example.invalid/media".utf8)] {
                try data.write(to: url)
                XCTAssertThrowsError(try LocalVideoPlayback.openMovie(url))
            }
            try container.signature.write(to: url)
            let input = try LocalVideoPlayback.openMovie(url)
            defer { try? input.close() }
            XCTAssertEqual(try input.offset(), 0)
            let arguments = LocalVideoPlayback.arguments(for: container)
            XCTAssertEqual(arguments[try XCTUnwrap(arguments.firstIndex(of: "-f")) + 1], "asf")
            XCTAssertEqual(arguments[try XCTUnwrap(arguments.firstIndex(of: "-protocol_whitelist")) + 1], "pipe")
            XCTAssertEqual(arguments[try XCTUnwrap(arguments.firstIndex(of: "-i")) + 1], "pipe:0")
        }
    }

    func testUntaggedAVCUsesSDRMetadataAndPreservesVideoRange() throws {
        let rangeKey = kCMFormatDescriptionExtension_FullRangeVideo as String
        let transferKey = kCMFormatDescriptionExtension_TransferFunction as String
        let matrixKey = kCMFormatDescriptionExtension_YCbCrMatrix as String
        let original = try Self.videoDescription(
            width: 420, height: 610, extensions: [rangeKey: true]
        )
        let corrected = try XCTUnwrap(VideoWallpaperColorPolicy.sdrDescription(for: original))
        let tags = try XCTUnwrap(CMFormatDescriptionGetExtensions(corrected) as? [String: Any])
        XCTAssertEqual(tags[rangeKey] as? Bool, true)
        XCTAssertEqual(tags[transferKey] as? String, kCMFormatDescriptionTransferFunction_sRGB as String)
        XCTAssertEqual(tags[matrixKey] as? String, kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)

        let tagged = try Self.videoDescription(
            width: 1920, height: 1080,
            extensions: [transferKey: kCVImageBufferTransferFunction_ITU_R_709_2]
        )
        XCTAssertNil(VideoWallpaperColorPolicy.sdrDescription(for: tagged))
        let untaggedHD = try Self.videoDescription(width: 1920, height: 1080, extensions: [:])
        let correctedHD = try XCTUnwrap(VideoWallpaperColorPolicy.sdrDescription(for: untaggedHD))
        let hdTags = try XCTUnwrap(CMFormatDescriptionGetExtensions(correctedHD) as? [String: Any])
        XCTAssertEqual(hdTags[matrixKey] as? String, kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
    }

    func testUntaggedMatrixFollowsCodedHeightAtTheSDLimit() throws {
        let key = kCMFormatDescriptionExtension_YCbCrMatrix as String
        for (width, height, matrix) in [(1282, 480, kCVImageBufferYCbCrMatrix_ITU_R_601_4),
                                        (406, 576, kCVImageBufferYCbCrMatrix_ITU_R_601_4),
                                        (408, 578, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
            let source = try Self.videoDescription(width: Int32(width), height: Int32(height), extensions: [:])
            let output = try XCTUnwrap(VideoWallpaperColorPolicy.sdrDescription(for: source))
            let tags = try XCTUnwrap(CMFormatDescriptionGetExtensions(output) as? [String: Any])
            XCTAssertEqual(tags[key] as? String, matrix as String)
        }
    }

    func testBroadcastAVCRetainsCodedMatrixAndRangeForDesktopPresentation() throws {
        let matrix = kCMFormatDescriptionExtension_YCbCrMatrix as String
        let transfer = kCMFormatDescriptionExtension_TransferFunction as String
        let primaries = kCMFormatDescriptionExtension_ColorPrimaries as String
        let fullRange = kCMFormatDescriptionExtension_FullRangeVideo as String
        let samples: [[String: Any]] = [
            [matrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2, fullRange: false,
             transfer: kCVImageBufferTransferFunction_ITU_R_709_2,
             primaries: kCVImageBufferColorPrimaries_ITU_R_709_2],
            [matrix: kCVImageBufferYCbCrMatrix_ITU_R_601_4, fullRange: true,
             transfer: kCVImageBufferTransferFunction_ITU_R_709_2,
             primaries: kCVImageBufferColorPrimaries_EBU_3213],
            [matrix: kCVImageBufferYCbCrMatrix_ITU_R_601_4, fullRange: false]
        ]
        for sample in samples {
            let source = try Self.videoDescription(width: 1920, height: 1080, extensions: sample)
            let corrected = try XCTUnwrap(VideoWallpaperColorPolicy.sdrDescription(for: source))
            let tags = try XCTUnwrap(CMFormatDescriptionGetExtensions(corrected) as? [String: Any])
            XCTAssertEqual(tags[fullRange] as? Bool, sample[fullRange] as? Bool)
            XCTAssertEqual(tags[matrix] as? String, sample[matrix] as? String)
            XCTAssertEqual(tags[transfer] as? String, kCMFormatDescriptionTransferFunction_sRGB as String)
            XCTAssertEqual(tags[primaries] as? String, kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
            XCTAssertNil(VideoWallpaperColorPolicy.sdrDescription(for: corrected))
        }
    }

    func testExplicitColorAndHDRDescriptionsArePreserved() throws {
        let matrix = kCMFormatDescriptionExtension_YCbCrMatrix as String
        let transfer = kCMFormatDescriptionExtension_TransferFunction as String
        let samples: [[String: Any]] = [
            [transfer: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ],
            [transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG],
            [transfer: kCMFormatDescriptionTransferFunction_sRGB],
            [kCMFormatDescriptionExtension_ColorPrimaries as String: kCVImageBufferColorPrimaries_P3_D65],
            [kCMFormatDescriptionExtension_GammaLevel as String: 2.2],
            [matrix: kCVImageBufferYCbCrMatrix_ITU_R_2020]
        ]
        for var sample in samples {
            if sample[matrix] == nil { sample[matrix] = kCVImageBufferYCbCrMatrix_ITU_R_709_2 }
            let source = try Self.videoDescription(width: 1920, height: 1080, extensions: sample)
            XCTAssertNil(VideoWallpaperColorPolicy.sdrDescription(for: source))
        }
    }

    private static func videoDescription(
        width: Int32, height: Int32, extensions: [String: Any]
    ) throws -> CMVideoFormatDescription {
        var result: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_H264,
            width: width, height: height, extensions: extensions as CFDictionary,
            formatDescriptionOut: &result
        )
        XCTAssertEqual(status, noErr)
        return try XCTUnwrap(result)
    }

    func testRateChangesKeepMovieMovingAndRespectPause() async throws {
        try await withTemporaryDirectory { root in
            let url = root.appendingPathComponent("speed.mov")
            try await Self.writeMovie(to: url, frameCount: 90)
            let renderer = try VideoWallpaperRenderer(url: url, scaling: .fill, muted: true)
            defer { renderer.stopAndRelease() }
            renderer.play()
            for rate in [1.0, 0.25, 2.0, 0.75] {
                renderer.setPlaybackRate(rate)
                let start = renderer.playbackTimeForTesting
                let deadline = ContinuousClock.now + .seconds(4)
                while ContinuousClock.now < deadline {
                    let time = renderer.playbackTimeForTesting
                    if time.isFinite && (!start.isFinite || abs(time - start) > 0.04) { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(renderer.playbackRateForTesting, Float(rate))
                XCTAssertLessThan(ContinuousClock.now, deadline, "Movie stalled at \(rate)x")
            }
            renderer.pause()
            renderer.setPlaybackRate(1.5)
            XCTAssertEqual(renderer.playbackRateForTesting, 0)
            renderer.play()
            XCTAssertEqual(renderer.playbackRateForTesting, 1.5)
        }
    }

    func testPausedStartupUsesNativeFrameWithoutStartingPlayback() async throws {
        try await withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mov")
            let previewURL = root.appendingPathComponent("preview.png")
            try await Self.writeMovie(to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)
            // Exercise the real decoder at source resolution independently of
            // whether AVPlayer wins the readiness race in this environment.
            let poster = try await VideoWallpaperRenderer.loadNativePoster(from: videoURL)
            XCTAssertEqual(CGSize(width: poster.width, height: poster.height), CGSize(width: 1280, height: 720))
            let renderer = try VideoWallpaperRenderer(
                url: videoURL, scaling: .fill, muted: true,
                preferredMaximumResolution: CGSize(width: 160, height: 90),
                fallbackImageURL: previewURL
            )
            defer { renderer.stopAndRelease() }
            renderer.pause()
            let preparation = try XCTUnwrap(renderer.posterPreparationTaskForTesting)
            await preparation.value
            if renderer.hasDisplayableVideoFrameForTesting {
                XCTAssertFalse(renderer.isShowingStaticFallbackForTesting)
            } else {
                XCTAssertEqual(renderer.fallbackPixelSizeForTesting, CGSize(width: 1280, height: 720))
                XCTAssertTrue(renderer.isShowingStaticFallbackForTesting)
            }
            XCTAssertEqual(renderer.playbackRateForTesting, 0, "Poster preparation must not start playback")
            XCTAssertFalse(renderer.hasActiveFirstFrameReadinessDeadlineForTesting)
        }
    }

    func testPauseDoesNotCancelPosterPreparation() async throws {
        try await withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("invalid media with a supported container suffix", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)
            let pending = DeferredPoster()
            let renderer = try VideoWallpaperRenderer(
                url: videoURL, scaling: .fill, muted: true, fallbackImageURL: previewURL,
                posterFrameLoader: { _ in await pending.load() }
            )
            defer { renderer.stopAndRelease() }
            let preparation = try XCTUnwrap(renderer.posterPreparationTaskForTesting)
            await pending.waitUntilRequested()
            renderer.pause()
            await pending.complete(with: try Self.posterImage())
            await preparation.value
            XCTAssertEqual(renderer.fallbackPixelSizeForTesting, CGSize(width: 640, height: 360))
            XCTAssertEqual(renderer.playbackRateForTesting, 0)
        }
    }

    func testReleasedRendererRejectsLatePosterEvenIfLoaderIgnoresCancellation() async throws {
        try await withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            try writeUTF8("invalid media with a supported container suffix", to: videoURL)
            let pending = DeferredPoster()
            let renderer = try VideoWallpaperRenderer(
                url: videoURL, scaling: .fill, muted: true,
                posterFrameLoader: { _ in await pending.load() }
            )
            let preparation = try XCTUnwrap(renderer.posterPreparationTaskForTesting)
            await pending.waitUntilRequested()
            renderer.stopAndRelease()
            await pending.complete(with: try Self.posterImage())
            await preparation.value
            XCTAssertNil(renderer.fallbackPixelSizeForTesting)
            XCTAssertFalse(renderer.isShowingStaticFallbackForTesting)
        }
    }

    func testPosterDeadlineRetainsPreviewAndRejectsLateFrame() async throws {
        try await withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("invalid media with a supported container suffix", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)
            let pending = DeferredPoster()
            let renderer = try VideoWallpaperRenderer(
                url: videoURL, scaling: .fill, muted: true, fallbackImageURL: previewURL,
                posterFrameLoader: { _ in await pending.load() }
            )
            defer { renderer.stopAndRelease() }
            let preparation = try XCTUnwrap(renderer.posterPreparationTaskForTesting)
            await pending.waitUntilRequested()
            renderer.expirePosterPreparationForTesting(generation: renderer.posterPreparationGenerationForTesting)
            await pending.complete(with: try Self.posterImage())
            await preparation.value
            XCTAssertEqual(renderer.fallbackPixelSizeForTesting, CGSize(width: 1, height: 1))
            XCTAssertNil(renderer.posterPreparationTaskForTesting)
        }
    }

    func testSignedMacOSAerialURLIsAcceptedWithoutGeneralRemoteVideoAccess() throws {
        let appleURL = try XCTUnwrap(URL(
            string: "https://sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov"
        ))
        let renderer = try VideoWallpaperRenderer(
            url: appleURL,
            scaling: .fill,
            muted: true
        )
        renderer.stopAndRelease()

        for rejectedURL in [
            "https://example.com/itunes-assets/Aerials126/Yosemite.mov",
            "http://sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov",
            "https://sylvan.apple.com.example.com/itunes-assets/Aerials126/Yosemite.mov",
            "https://user@sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov",
        ] {
            let url = try XCTUnwrap(URL(string: rejectedURL))
            XCTAssertThrowsError(
                try VideoWallpaperRenderer(url: url, scaling: .fill, muted: true),
                "Expected remote source policy to reject \(rejectedURL)"
            )
        }
    }

    func testUnsupportedVideoUsesValidatedAuthoredPreviewImmediately() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.wmv")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("unsupported video fixture", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)

            let renderer = try VideoWallpaperRenderer(
                url: videoURL,
                scaling: .fill,
                muted: true,
                fallbackImageURL: previewURL
            )

            XCTAssertTrue(renderer.isShowingStaticFallbackForTesting)
            renderer.stopAndRelease()
        }
    }

    func testUnsupportedVideoWithoutDecodablePreviewFailsInsteadOfReportingSuccess() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.webm")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("unsupported video fixture", to: videoURL)
            try writeUTF8("not an image", to: previewURL)

            XCTAssertThrowsError(
                try VideoWallpaperRenderer(
                    url: videoURL,
                    scaling: .fill,
                    muted: true,
                    fallbackImageURL: previewURL
                )
            ) { error in
                guard case WallpaperRendererError.unplayableVideo(videoURL) = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
        }
    }

    func testUnsupportedVideoRejectsSymlinkedPreviewFallback() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.wmv")
            let previewURL = root.appendingPathComponent("preview.png")
            let previewLinkURL = root.appendingPathComponent("preview-link.png")
            try writeUTF8("unsupported video fixture", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)
            try FileManager.default.createSymbolicLink(
                at: previewLinkURL,
                withDestinationURL: previewURL
            )

            XCTAssertThrowsError(
                try VideoWallpaperRenderer(
                    url: videoURL,
                    scaling: .fill,
                    muted: true,
                    fallbackImageURL: previewLinkURL
                )
            )
        }
    }

    func testSupportedContainerKeepsPreviewVisibleUntilAVPlayerProducesAFrame() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("invalid media with a supported container suffix", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)

            let renderer = try VideoWallpaperRenderer(
                url: videoURL,
                scaling: .fill,
                muted: true,
                fallbackImageURL: previewURL
            )

            XCTAssertTrue(renderer.isShowingStaticFallbackForTesting)
            XCTAssertEqual(renderer.fallbackContentsGravityForTesting, .resizeAspectFill)
            renderer.stopAndRelease()
        }
    }

    func testStaticVideoFallbackTracksUpdatedWallpaperScaling() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.wmv")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("unsupported video fixture", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)

            let renderer = try VideoWallpaperRenderer(
                url: videoURL,
                scaling: .fit,
                muted: true,
                fallbackImageURL: previewURL
            )
            XCTAssertEqual(renderer.fallbackContentsGravityForTesting, .resizeAspect)

            renderer.setScaling(.free)
            XCTAssertEqual(renderer.fallbackContentsGravityForTesting, .resizeAspect)

            renderer.setScaling(.stretch)
            XCTAssertEqual(renderer.fallbackContentsGravityForTesting, .resize)

            renderer.setScaling(.center)
            XCTAssertEqual(renderer.fallbackContentsGravityForTesting, .center)
            renderer.stopAndRelease()
        }
    }

    func testFirstFrameReadinessDeadlineRetainsValidatedStaticFallback() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("invalid media with a supported container suffix", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)
            var reportedErrors: [Error] = []

            let renderer = try VideoWallpaperRenderer(
                url: videoURL,
                scaling: .fill,
                muted: true,
                fallbackImageURL: previewURL,
                firstFrameReadinessTimeout: .seconds(30),
                playbackFailureHandler: { reportedErrors.append($0) }
            )
            renderer.play()
            let generation = renderer.playbackReadinessGenerationForTesting

            XCTAssertTrue(renderer.hasActiveFirstFrameReadinessDeadlineForTesting)
            renderer.expireFirstFrameReadinessDeadlineForTesting(generation: generation)
            renderer.expireFirstFrameReadinessDeadlineForTesting(generation: generation)

            XCTAssertTrue(reportedErrors.isEmpty)
            XCTAssertTrue(renderer.isShowingStaticFallbackForTesting)
            XCTAssertFalse(renderer.hasActiveFirstFrameReadinessDeadlineForTesting)
            renderer.stopAndRelease()
        }
    }

    func testFirstFrameReadinessDeadlineReportsFailureExactlyOnceWithoutFallback() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            try writeUTF8("invalid media with a supported container suffix", to: videoURL)
            var reportedErrors: [Error] = []

            let renderer = try VideoWallpaperRenderer(
                url: videoURL,
                scaling: .fill,
                muted: true,
                firstFrameReadinessTimeout: .seconds(30),
                playbackFailureHandler: { reportedErrors.append($0) }
            )
            renderer.play()
            let generation = renderer.playbackReadinessGenerationForTesting

            renderer.expireFirstFrameReadinessDeadlineForTesting(generation: generation)
            renderer.expireFirstFrameReadinessDeadlineForTesting(generation: generation)

            XCTAssertEqual(reportedErrors.count, 1)
            XCTAssertFalse(renderer.isShowingStaticFallbackForTesting)
            XCTAssertFalse(renderer.hasActiveFirstFrameReadinessDeadlineForTesting)
            guard let reportedError = reportedErrors.first as? WallpaperRendererError,
                  case let .videoWallpaperFailed(url, reason) = reportedError else {
                return XCTFail("Unexpected error: \(String(describing: reportedErrors.first))")
            }
            XCTAssertEqual(url, videoURL)
            XCTAssertTrue(reason.contains("readiness deadline"))
            renderer.stopAndRelease()
        }
    }

    func testPauseCancelsReadinessDeadlineAndStaleExpiryCannotFailRenderer() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("invalid media with a supported container suffix", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)
            var reportedErrors: [Error] = []

            let renderer = try VideoWallpaperRenderer(
                url: videoURL,
                scaling: .fill,
                muted: true,
                fallbackImageURL: previewURL,
                firstFrameReadinessTimeout: .seconds(30),
                playbackFailureHandler: { reportedErrors.append($0) }
            )
            renderer.play()
            let playingGeneration = renderer.playbackReadinessGenerationForTesting
            renderer.play()
            XCTAssertEqual(
                renderer.playbackReadinessGenerationForTesting,
                playingGeneration,
                "Repeated play decisions must not restart the bounded first-frame window"
            )
            renderer.pause()

            XCTAssertFalse(renderer.hasActiveFirstFrameReadinessDeadlineForTesting)
            renderer.expireFirstFrameReadinessDeadlineForTesting(
                generation: playingGeneration
            )
            XCTAssertTrue(reportedErrors.isEmpty)

            renderer.play()
            XCTAssertNotEqual(
                renderer.playbackReadinessGenerationForTesting,
                playingGeneration
            )
            XCTAssertTrue(renderer.hasActiveFirstFrameReadinessDeadlineForTesting)
            renderer.stopAndRelease()
            renderer.expireFirstFrameReadinessDeadlineForTesting()
            XCTAssertTrue(reportedErrors.isEmpty)
        }
    }

    func testFirstFrameReadinessCancelsDeadlineAndRejectsStaleGeneration() throws {
        try withTemporaryDirectory { root in
            let videoURL = root.appendingPathComponent("wallpaper.mp4")
            let previewURL = root.appendingPathComponent("preview.png")
            try writeUTF8("invalid media with a supported container suffix", to: videoURL)
            try Self.tinyPNGData().write(to: previewURL)
            var reportedErrors: [Error] = []

            let renderer = try VideoWallpaperRenderer(
                url: videoURL,
                scaling: .fill,
                muted: true,
                fallbackImageURL: previewURL,
                firstFrameReadinessTimeout: .seconds(30),
                playbackFailureHandler: { reportedErrors.append($0) }
            )
            renderer.play()
            let currentReadinessGeneration = renderer.playbackReadinessGenerationForTesting
            let currentObservationGeneration = renderer.observationGenerationForTesting

            renderer.expireFirstFrameReadinessDeadlineForTesting(
                generation: currentReadinessGeneration &- 1
            )
            XCTAssertTrue(reportedErrors.isEmpty)
            XCTAssertTrue(renderer.hasActiveFirstFrameReadinessDeadlineForTesting)

            renderer.confirmFirstFrameReadyForTesting(
                generation: currentObservationGeneration
            )
            renderer.expireFirstFrameReadinessDeadlineForTesting(
                generation: currentReadinessGeneration
            )
            XCTAssertFalse(renderer.hasActiveFirstFrameReadinessDeadlineForTesting)
            XCTAssertTrue(reportedErrors.isEmpty)
            renderer.stopAndRelease()
        }
    }

    private static func tinyPNGData() throws -> Data {
        try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
    }

    private static func posterImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        return try XCTUnwrap(context.makeImage())
    }

    static func writeMovie(to url: URL, frameCount: Int = 6) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 1280, AVVideoHeightKey: 720,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 1280, kCVPixelBufferHeightKey as String: 720,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                if let error = writer.error { throw error }
                await Task.yield()
            }
            var pixel: CVPixelBuffer?
            let pool = try XCTUnwrap(adaptor.pixelBufferPool)
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel), kCVReturnSuccess)
            let buffer = try XCTUnwrap(pixel)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(40 + frame * 20), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}

private actor DeferredPoster {
    private var request: CheckedContinuation<CGImage, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    func load() async -> CGImage {
        await withCheckedContinuation { continuation in
            request = continuation
            waiter?.resume()
            waiter = nil
        }
    }

    func waitUntilRequested() async {
        if request != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func complete(with image: CGImage) {
        request?.resume(returning: image)
        request = nil
    }
}
