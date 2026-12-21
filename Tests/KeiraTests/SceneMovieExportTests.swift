@preconcurrency import AVFoundation
import ImageIO
import IOSurface
import XCTest
@testable import Keira

final class SceneMovieExportTests: XCTestCase {
    @MainActor
    func testPairedVideoAndPhotoHaveMatchingIDsAndTimedTrack() async throws {
        let size = SceneMovieExport.livePhoto.size
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let surface = try XCTUnwrap(IOSurfaceCreate([
            kIOSurfaceWidth: Int(size.width), kIOSurfaceHeight: Int(size.height),
            kIOSurfaceBytesPerElement: 4, kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA,
            kIOSurfaceIsGlobal: true
        ] as CFDictionary))
        var count = 0
        try await SceneMovieWriter().write(.livePhoto, directory: directory, surfaceID: IOSurfaceGetID(surface)) {
            count = $0
        }
        withExtendedLifetime(surface) {}
        XCTAssertEqual(count, 90)
        let url = directory.appendingPathComponent("Keira.jpg")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let info = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
        let maker = try XCTUnwrap(info[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any])
        let stillID = try XCTUnwrap(maker["17"] as? String)
        let asset = AVURLAsset(url: directory.appendingPathComponent("Keira.mov"))
        let tags = try await asset.load(.metadata)
        let item = try XCTUnwrap(tags.first { $0.identifier == .quickTimeMetadataContentIdentifier })
        let videoID = try await item.load(.stringValue)
        let tracks = try await asset.loadTracks(withMediaType: .metadata)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(videoID, stillID)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(duration.seconds, 3, accuracy: 0.04)
    }

    @MainActor
    func testAndroidClipDurationAndInvalidSurface() async throws {
        XCTAssertEqual(SceneMovieExport.android.frameCount, 300)
        do {
            try await SceneMovieWriter().write(.android, directory: FileManager.default.temporaryDirectory,
                                               surfaceID: 0) { _ in XCTFail() }
            XCTFail("Accepted a missing surface")
        } catch SceneOutputError.surface {}
    }
}
