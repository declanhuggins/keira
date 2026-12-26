import Foundation
import XCTest
@testable import Keira

final class LibraryScannerCacheTests: XCTestCase {
    func testUnchangedProjectUsesCachedMetadataAcrossScans() throws {
        try withTemporaryDirectory { root in
            let projectDirectory = try makeProject(in: root, title: "Cached")
            let loader = CountingProjectLoader()
            let scanner = makeScanner(loader: loader)

            let first = scan(projectDirectory, with: scanner)
            let second = scan(projectDirectory, with: scanner)

            XCTAssertEqual(first.projects, second.projects)
            XCTAssertEqual(loader.invocationCount, 1)
        }
    }

    func testManifestContentChangeInvalidatesCacheImmediately() throws {
        try withTemporaryDirectory { root in
            let projectDirectory = try makeProject(in: root, title: "Before")
            let loader = CountingProjectLoader()
            let scanner = makeScanner(loader: loader)

            XCTAssertEqual(scan(projectDirectory, with: scanner).projects.first?.title, "Before")
            try writeManifest(to: projectDirectory, title: "After")
            XCTAssertEqual(scan(projectDirectory, with: scanner).projects.first?.title, "After")
            XCTAssertEqual(loader.invocationCount, 2)
        }
    }

    func testDirectoryMembershipChangeInvalidatesCachedFileSize() throws {
        try withTemporaryDirectory { root in
            let projectDirectory = try makeProject(in: root, title: "Growing")
            let loader = CountingProjectLoader()
            let scanner = makeScanner(loader: loader)

            let initialSize = try XCTUnwrap(scan(projectDirectory, with: scanner).projects.first?.fileSize)
            try writeUTF8(
                String(repeating: "x", count: 4_096),
                to: projectDirectory.appendingPathComponent("new-payload.bin")
            )
            // Make the invalidation deterministic even on filesystems with
            // coarse directory timestamp resolution.
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: 3_600)],
                ofItemAtPath: projectDirectory.path
            )

            let updatedSize = try XCTUnwrap(scan(projectDirectory, with: scanner).projects.first?.fileSize)
            XCTAssertGreaterThan(updatedSize, initialSize)
            XCTAssertEqual(loader.invocationCount, 2)
        }
    }

    func testInvalidManifestNeverFallsBackToStaleCachedProject() throws {
        try withTemporaryDirectory { root in
            let projectDirectory = try makeProject(in: root, title: "Initially Valid")
            let loader = CountingProjectLoader()
            let scanner = makeScanner(loader: loader)

            XCTAssertEqual(scan(projectDirectory, with: scanner).projects.count, 1)
            try writeUTF8("{not-json", to: projectDirectory.appendingPathComponent("project.json"))

            let invalidResult = scan(projectDirectory, with: scanner)
            XCTAssertTrue(invalidResult.projects.isEmpty)
            XCTAssertEqual(invalidResult.warnings.count, 1)
            XCTAssertEqual(loader.invocationCount, 2)
        }
    }

    func testMaximumAgeEventuallyRechecksNestedInPlaceChanges() throws {
        try withTemporaryDirectory { root in
            let projectDirectory = try makeProject(in: root, title: "Bounded")
            let loader = CountingProjectLoader()
            let clock = TestMonotonicClock()
            let scanner = LibraryScanner(
                cacheValidityInterval: 60,
                currentTime: { clock.time },
                projectLoader: { try loader.load($0) }
            )

            _ = scan(projectDirectory, with: scanner)
            _ = scan(projectDirectory, with: scanner)
            XCTAssertEqual(loader.invocationCount, 1)

            clock.advance(by: 61)
            _ = scan(projectDirectory, with: scanner)
            XCTAssertEqual(loader.invocationCount, 2)
        }
    }

    func testLegacyApplicationWallpaperIsNotSurfacedInLibrary() throws {
        try withTemporaryDirectory { root in
            let projectDirectory = root.appendingPathComponent("application", isDirectory: true)
            try writeJSON(
                [
                    "title": "Legacy Executable",
                    "type": "application",
                    "file": "wallpaper.exe",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try writeUTF8("not executable", to: projectDirectory.appendingPathComponent("wallpaper.exe"))

            let result = LibraryScanner().scan(
                workshopContentDirectories: [],
                customRoots: [projectDirectory],
                bundledProjectDirectory: nil
            )

            XCTAssertTrue(result.projects.isEmpty)
            XCTAssertTrue(result.warnings.isEmpty)
        }
    }

    private func makeScanner(loader: CountingProjectLoader) -> LibraryScanner {
        LibraryScanner(
            cacheValidityInterval: 3_600,
            projectLoader: { try loader.load($0) }
        )
    }

    private func scan(_ projectDirectory: URL, with scanner: LibraryScanner) -> LibraryScanResult {
        scanner.scan(
            workshopContentDirectories: [],
            customRoots: [projectDirectory],
            bundledProjectDirectory: nil
        )
    }

    private func makeProject(in root: URL, title: String) throws -> URL {
        let projectDirectory = root.appendingPathComponent("project", isDirectory: true)
        try writeManifest(to: projectDirectory, title: title)
        try writeUTF8("payload", to: projectDirectory.appendingPathComponent("wallpaper.png"))
        return projectDirectory
    }

    private func writeManifest(to projectDirectory: URL, title: String) throws {
        try writeJSON(
            [
                "title": title,
                "type": "image",
                "file": "wallpaper.png",
            ],
            to: projectDirectory.appendingPathComponent("project.json")
        )
    }
}

private final class CountingProjectLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var invocationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func load(_ directoryURL: URL) throws -> WallpaperProject {
        lock.lock()
        count += 1
        lock.unlock()
        return try ProjectParser().parse(directoryURL: directoryURL)
    }
}

private final class TestMonotonicClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0

    var time: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        value += interval
        lock.unlock()
    }
}
