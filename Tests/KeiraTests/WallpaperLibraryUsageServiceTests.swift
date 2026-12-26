import Foundation
import XCTest
@testable import Keira

final class WallpaperLibraryUsageServiceTests: XCTestCase {
    func testMeasuresDefaultExternalManagedAndCustomLibrariesWithoutDoubleCounting() throws {
        try withTemporaryDirectory { home in
            let paths = KeiraFileSystemPaths(homeDirectory: home)
            let primarySteam = home.appendingPathComponent("Primary Steam", isDirectory: true)
            let externalSteam = home.appendingPathComponent("External Steam", isDirectory: true)
            let primaryContent = wallpaperContentDirectory(in: primarySteam)
            let externalContent = wallpaperContentDirectory(in: externalSteam)
            let customRoot = home.appendingPathComponent("My Wallpapers", isDirectory: true)
            try createDirectory(primaryContent)
            try createDirectory(externalContent)
            try createDirectory(paths.importedWallpapersRoot)
            try createDirectory(customRoot)

            try Data(repeating: 1, count: 10).write(
                to: primaryContent.appendingPathComponent("primary.mp4")
            )
            try Data(repeating: 2, count: 20).write(
                to: externalContent.appendingPathComponent("external.mp4")
            )
            try Data(repeating: 3, count: 3).write(
                to: paths.importedWallpapersRoot.appendingPathComponent("imported.zip")
            )
            try Data(repeating: 4, count: 4).write(
                to: customRoot.appendingPathComponent("custom.webm")
            )

            let libraryFolders = """
            "libraryfolders"
            {
                "0" { "path" "\(escapedVDFString(primarySteam.path))" }
                "1" { "path" "\(escapedVDFString(externalSteam.path))" }
            }
            """
            try writeUTF8(
                libraryFolders,
                to: primarySteam.appendingPathComponent("steamapps/libraryfolders.vdf")
            )

            let outsideFile = home.appendingPathComponent("outside.dat")
            try Data(repeating: 9, count: 99).write(to: outsideFile)
            try FileManager.default.createSymbolicLink(
                at: customRoot.appendingPathComponent("outside-link"),
                withDestinationURL: outsideFile
            )

            let snapshot = try WallpaperLibraryUsageService(
                paths: paths,
                locator: SteamLibraryLocator(defaultSteamRoot: primarySteam)
            ).usageSnapshot(customRoots: [externalSteam, customRoot], now: .distantPast)

            XCTAssertEqual(snapshot.totalByteCount, 37)
            XCTAssertEqual(snapshot.totalFileCount, 4)
            XCTAssertEqual(snapshot.categories.filter { $0.kind == .steam }.count, 2)
            XCTAssertEqual(snapshot.categories.filter { $0.kind == .imported }.count, 1)
            XCTAssertEqual(snapshot.categories.filter { $0.kind == .custom }.count, 1)
            XCTAssertFalse(snapshot.categories.contains { $0.directoryURL == externalSteam })
        }
    }

    private func wallpaperContentDirectory(in libraryRoot: URL) -> URL {
        libraryRoot.appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true)
    }
}
