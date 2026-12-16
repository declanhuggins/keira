import Foundation
import XCTest
@testable import KEIRA

final class CacheManagementServiceTests: XCTestCase {
    func testUsageAndSelectiveClearStayInsideManagedCache() throws {
        try withTemporaryDirectory { home in
            let paths = KEIRAFileSystemPaths(homeDirectory: home)
            try FileManager.default.createDirectory(
                at: paths.appleAerialVideoCacheDirectory,
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: paths.systemWallpaperSnapshotsDirectory,
                withIntermediateDirectories: true
            )
            let aerial = paths.appleAerialVideoCacheDirectory.appendingPathComponent("a.mov")
            let snapshot = paths.systemWallpaperSnapshotsDirectory.appendingPathComponent("a.png")
            try Data(repeating: 1, count: 9).write(to: aerial)
            try Data(repeating: 2, count: 4).write(to: snapshot)

            let service = CacheManagementService(paths: paths)
            let usage = try service.usageSnapshot(now: .distantPast)
            XCTAssertEqual(usage.totalByteCount, 13)
            XCTAssertEqual(usage.totalFileCount, 2)

            let cleared = try service.clear(categoryID: "apple-aerials")
            XCTAssertFalse(FileManager.default.fileExists(atPath: aerial.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: snapshot.path))
            XCTAssertEqual(cleared.totalByteCount, 4)
        }
    }

    func testClearPreservesActiveFileAndDoesNotFollowSymlink() throws {
        try withTemporaryDirectory { home in
            let paths = KEIRAFileSystemPaths(homeDirectory: home)
            let cache = paths.appleAerialVideoCacheDirectory
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let protected = cache.appendingPathComponent("active.mov")
            let removable = cache.appendingPathComponent("old.mov")
            let outside = home.appendingPathComponent("outside.txt")
            let link = cache.appendingPathComponent("outside-link")
            try Data([1]).write(to: protected)
            try Data([2]).write(to: removable)
            try Data([3]).write(to: outside)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

            let service = CacheManagementService(paths: paths)
            _ = try service.clear(preserving: [protected])

            XCTAssertTrue(FileManager.default.fileExists(atPath: protected.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: removable.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
        }
    }
}
