import Foundation
import XCTest
@testable import Keira

final class AppleAerialMediaCacheTests: XCTestCase {
    private final class DownloadRecorder: @unchecked Sendable {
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

    func testUsesFullVideoAlreadyDownloadedByMacOS() async throws {
        try await withTemporaryDirectory { root in
            let assetID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            let systemDirectory = root.appendingPathComponent("System", isDirectory: true)
            try FileManager.default.createDirectory(
                at: systemDirectory,
                withIntermediateDirectories: true
            )
            let systemVideo = systemDirectory.appendingPathComponent("\(assetID).mov")
            try Data(repeating: 0x4b, count: 4_096).write(to: systemVideo)
            let recorder = DownloadRecorder()
            let cache = AppleAerialMediaCache(
                cacheDirectoryURL: root.appendingPathComponent("Cache", isDirectory: true),
                systemAerialVideoDirectoryURL: systemDirectory,
                downloader: { _, _, _ in recorder.record() }
            )

            let resolved = try await cache.localVideoURL(
                for: try XCTUnwrap(URL(
                    string: "https://sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov"
                )),
                projectID: "macos-aerial:\(assetID.lowercased())"
            )

            XCTAssertEqual(resolved, systemVideo)
            XCTAssertEqual(recorder.callCount, 0)
        }
    }

    func testDownloadsExactAppleMovieOnceAndReusesStableCache() async throws {
        try await withTemporaryDirectory { root in
            let assetID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            let cacheDirectory = root.appendingPathComponent("Cache", isDirectory: true)
            let recorder = DownloadRecorder()
            let cache = AppleAerialMediaCache(
                cacheDirectoryURL: cacheDirectory,
                systemAerialVideoDirectoryURL: root.appendingPathComponent("Missing"),
                downloader: { _, stagingURL, _ in
                    recorder.record()
                    try Data(repeating: 0x51, count: 8_192).write(to: stagingURL)
                }
            )
            let sourceURL = try XCTUnwrap(URL(
                string: "https://sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov"
            ))

            let first = try await cache.localVideoURL(
                for: sourceURL,
                projectID: "macos-aerial:\(assetID.lowercased())"
            )
            let second = try await cache.localVideoURL(
                for: sourceURL,
                projectID: "macos-aerial:\(assetID.lowercased())"
            )

            XCTAssertEqual(first, second)
            XCTAssertEqual(first.lastPathComponent, "\(assetID).mov")
            XCTAssertEqual(recorder.callCount, 1)
            XCTAssertEqual(try Data(contentsOf: first).count, 8_192)
        }
    }

    func testRejectsNonAppleSourceBeforeDownload() async throws {
        try await withTemporaryDirectory { root in
            let recorder = DownloadRecorder()
            let cache = AppleAerialMediaCache(
                cacheDirectoryURL: root.appendingPathComponent("Cache"),
                systemAerialVideoDirectoryURL: root.appendingPathComponent("System"),
                downloader: { _, _, _ in recorder.record() }
            )

            do {
                _ = try await cache.localVideoURL(
                    for: try XCTUnwrap(URL(string: "https://example.com/Aerials/video.mov")),
                    projectID: "macos-aerial:6324f6eb-e0f1-468f-ac2e-a983ebddd53b"
                )
                XCTFail("An untrusted Aerial host unexpectedly reached the downloader")
            } catch let error as AppleAerialMediaCacheError {
                guard case .untrustedSource = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
            }
            XCTAssertEqual(recorder.callCount, 0)
        }
    }

    func testCachedLookupUsesSystemMovieWithoutCreatingCache() async throws {
        try await withTemporaryDirectory { root in
            let assetID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            let systemDirectory = root.appendingPathComponent("System", isDirectory: true)
            let cacheDirectory = root.appendingPathComponent("Missing/Cache", isDirectory: true)
            try FileManager.default.createDirectory(at: systemDirectory, withIntermediateDirectories: true)
            let movie = systemDirectory.appendingPathComponent("\(assetID).mp4")
            try Data(repeating: 0x4b, count: 4_096).write(to: movie)
            let recorder = DownloadRecorder()
            let cache = AppleAerialMediaCache(
                cacheDirectoryURL: cacheDirectory,
                systemAerialVideoDirectoryURL: systemDirectory,
                downloader: { _, _, _ in recorder.record() }
            )

            let resolved = try await cache.cachedVideoURL(
                for: Self.sourceURL, projectID: "macos-aerial:\(assetID.lowercased())"
            )

            XCTAssertEqual(resolved, movie)
            XCTAssertEqual(recorder.callCount, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDirectory.deletingLastPathComponent().path))
        }
    }

    func testCachedLookupUsesExistingCacheWithoutWritingOrDownloading() async throws {
        try await withTemporaryDirectory { root in
            let assetID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            let cacheDirectory = root.appendingPathComponent("Cache", isDirectory: true)
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let movie = cacheDirectory.appendingPathComponent("\(assetID).mov")
            let bytes = Data(repeating: 0x51, count: 8_192)
            try bytes.write(to: movie)
            try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: cacheDirectory.path)
            let before = try FileManager.default.attributesOfItem(atPath: movie.path)
            let recorder = DownloadRecorder()
            let cache = AppleAerialMediaCache(
                cacheDirectoryURL: cacheDirectory,
                systemAerialVideoDirectoryURL: root.appendingPathComponent("MissingSystem"),
                downloader: { _, _, _ in recorder.record() }
            )

            let resolved = try await cache.cachedVideoURL(for: Self.sourceURL, projectID: "macos-aerial:\(assetID)")

            XCTAssertEqual(resolved, movie)
            XCTAssertEqual(recorder.callCount, 0)
            XCTAssertEqual(try Data(contentsOf: movie), bytes)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path), [movie.lastPathComponent])
            let after = try FileManager.default.attributesOfItem(atPath: movie.path)
            XCTAssertEqual(after[.modificationDate] as? Date, before[.modificationDate] as? Date)
            let directoryAttributes = try FileManager.default.attributesOfItem(atPath: cacheDirectory.path)
            XCTAssertEqual((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o750)
        }
    }

    func testCachedLookupMissDoesNotDownloadOrCreateDirectories() async throws {
        try await withTemporaryDirectory { root in
            let recorder = DownloadRecorder()
            let cache = AppleAerialMediaCache(
                cacheDirectoryURL: root.appendingPathComponent("Missing/Cache"),
                systemAerialVideoDirectoryURL: root.appendingPathComponent("MissingSystem"),
                downloader: { _, _, _ in recorder.record() }
            )

            let resolved = try await cache.cachedVideoURL(
                for: Self.sourceURL, projectID: "macos-aerial:6324f6eb-e0f1-468f-ac2e-a983ebddd53b"
            )

            XCTAssertNil(resolved)
            XCTAssertEqual(recorder.callCount, 0)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    func testCachedLookupRejectsUntrustedSourceEvenWhenMovieExists() async throws {
        try await withTemporaryDirectory { root in
            let assetID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            let movie = root.appendingPathComponent("\(assetID).mov")
            try Data(repeating: 0x51, count: 4_096).write(to: movie)
            let recorder = DownloadRecorder()
            let cache = AppleAerialMediaCache(
                cacheDirectoryURL: root,
                systemAerialVideoDirectoryURL: root,
                downloader: { _, _, _ in recorder.record() }
            )
            for (source, projectID) in [
                (URL(string: "https://example.com/Aerials/video.mov")!, "macos-aerial:\(assetID)"),
                (Self.sourceURL, "macos-aerial:../\(assetID)")
            ] {
                do {
                    _ = try await cache.cachedVideoURL(for: source, projectID: projectID)
                    XCTFail("Untrusted source identity resolved a local movie")
                } catch let error as AppleAerialMediaCacheError {
                    guard case .untrustedSource = error else { return XCTFail("Unexpected error: \(error)") }
                }
            }
            XCTAssertEqual(recorder.callCount, 0)
        }
    }

    func testCachedLookupRejectsSymlinkedMovieAndCacheDirectory() async throws {
        try await withTemporaryDirectory { root in
            let assetID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            let directory = root.appendingPathComponent("Cache", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let outside = root.appendingPathComponent("outside.mov")
            try Data(repeating: 0x51, count: 4_096).write(to: outside)
            let linkedMovie = directory.appendingPathComponent("\(assetID).mov")
            try FileManager.default.createSymbolicLink(at: linkedMovie, withDestinationURL: outside)
            let linkedDirectory = root.appendingPathComponent("LinkedCache", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: directory)
            let recorder = DownloadRecorder()
            for cacheDirectory in [directory, linkedDirectory] {
                let cache = AppleAerialMediaCache(
                    cacheDirectoryURL: cacheDirectory,
                    systemAerialVideoDirectoryURL: root.appendingPathComponent("MissingSystem"),
                    downloader: { _, _, _ in recorder.record() }
                )
                do {
                    _ = try await cache.cachedVideoURL(for: Self.sourceURL, projectID: "macos-aerial:\(assetID)")
                    XCTFail("A symlinked movie/cache was accepted")
                } catch let error as AppleAerialMediaCacheError {
                    guard case .unsafeCache = error else { return XCTFail("Unexpected error: \(error)") }
                }
            }
            XCTAssertEqual(recorder.callCount, 0)
            XCTAssertEqual(try Data(contentsOf: outside).count, 4_096)
        }
    }

    func testCachedLookupDoesNotReturnSymlinkedSystemMovieOrEmptyCacheFile() async throws {
        try await withTemporaryDirectory { root in
            let assetID = "6324F6EB-E0F1-468F-AC2E-A983EBDDD53B"
            let systemDirectory = root.appendingPathComponent("System", isDirectory: true)
            let cacheDirectory = root.appendingPathComponent("Cache", isDirectory: true)
            for directory in [systemDirectory, cacheDirectory] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let outside = root.appendingPathComponent("outside.mov")
            try Data(repeating: 0x51, count: 4_096).write(to: outside)
            try FileManager.default.createSymbolicLink(
                at: systemDirectory.appendingPathComponent("\(assetID).mov"),
                withDestinationURL: outside
            )
            let cachedMovie = cacheDirectory.appendingPathComponent("\(assetID).mov")
            try Data().write(to: cachedMovie)
            let recorder = DownloadRecorder()
            let cache = AppleAerialMediaCache(
                cacheDirectoryURL: cacheDirectory,
                systemAerialVideoDirectoryURL: systemDirectory,
                downloader: { _, _, _ in recorder.record() }
            )

            let resolved = try await cache.cachedVideoURL(for: Self.sourceURL, projectID: "macos-aerial:\(assetID)")

            XCTAssertNil(resolved)
            XCTAssertEqual(recorder.callCount, 0)
            XCTAssertEqual(try Data(contentsOf: cachedMovie).count, 0)
        }
    }

    private static let sourceURL = URL(string: "https://sylvan.apple.com/itunes-assets/Aerials126/Yosemite.mov")!
}
