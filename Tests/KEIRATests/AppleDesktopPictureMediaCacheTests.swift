import Foundation
import XCTest
@testable import KEIRA

final class AppleDesktopPictureMediaCacheTests: XCTestCase {
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func record() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        var callCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    func testDownloadsExtractsAndReusesFullResolutionImage() async throws {
        try await withTemporaryDirectory { root in
            let recorder = Recorder()
            let cache = AppleDesktopPictureMediaCache(
                cacheDirectoryURL: root.appendingPathComponent("Cache", isDirectory: true),
                downloader: { _, archiveURL, _ in
                    recorder.record()
                    try Data("archive".utf8).write(to: archiveURL)
                },
                extractor: { _, destinationURL in
                    let imageURL = destinationURL.appendingPathComponent("AssetData/Picture.png")
                    try FileManager.default.createDirectory(
                        at: imageURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try Self.tinyPNGData().write(to: imageURL)
                }
            )
            let sourceURL = try XCTUnwrap(URL(
                string: "https://updates.cdn-apple.com/2025/mobileassets/072-29818/example/com_apple_MobileAsset_DesktopPicture/example.zip"
            ))

            let first = try await cache.localImageURL(
                for: sourceURL,
                projectID: "macos-picture:big-sur-mountains"
            )
            let second = try await cache.localImageURL(
                for: sourceURL,
                projectID: "macos-picture:big-sur-mountains"
            )

            XCTAssertEqual(first, second)
            XCTAssertEqual(first.pathExtension, "png")
            XCTAssertEqual(recorder.callCount, 1)
        }
    }

    func testRejectsUntrustedPackageBeforeDownload() async throws {
        try await withTemporaryDirectory { root in
            let recorder = Recorder()
            let cache = AppleDesktopPictureMediaCache(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                downloader: { _, _, _ in recorder.record() },
                extractor: { _, _ in }
            )
            do {
                _ = try await cache.localImageURL(
                    for: try XCTUnwrap(URL(string: "https://example.com/mobileassets/picture.zip")),
                    projectID: "macos-picture:picture"
                )
                XCTFail("An untrusted package unexpectedly reached the downloader")
            } catch let error as AppleDesktopPictureMediaCacheError {
                guard case .untrustedSource = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
            XCTAssertEqual(recorder.callCount, 0)
        }
    }

    private nonisolated static func tinyPNGData() throws -> Data {
        try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))
    }
}
