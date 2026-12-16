import Foundation
import XCTest
import KEIRA

final class SteamLibraryLocatorTests: XCTestCase {
    func testDiscoversWallpaperEngineContentAcrossSteamLibraries() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let mainLibrary = temporaryDirectory.appendingPathComponent("Main Steam", isDirectory: true)
            let externalLibrary = temporaryDirectory.appendingPathComponent("External Steam", isDirectory: true)
            let legacyLibrary = temporaryDirectory.appendingPathComponent("Legacy Steam", isDirectory: true)
            let mainContent = wallpaperContentDirectory(in: mainLibrary)
            let externalContent = wallpaperContentDirectory(in: externalLibrary)
            try createDirectory(mainContent)
            try createDirectory(externalContent)
            try createDirectory(legacyLibrary)

            let libraryFolders = """
            "libraryfolders"
            {
                "0" { "path" "\(escapedVDFString(mainLibrary.path))" }
                "1" { "path" "\(escapedVDFString(externalLibrary.path))" }
                "2" "\(escapedVDFString(legacyLibrary.path))"
            }
            """
            try writeUTF8(
                libraryFolders,
                to: mainLibrary.appendingPathComponent("steamapps/libraryfolders.vdf", isDirectory: false)
            )

            let directories = SteamLibraryLocator(defaultSteamRoot: mainLibrary)
                .discoverWorkshopContentDirectories(customRoots: [externalLibrary, mainContent])

            XCTAssertEqual(
                Set(directories.map(\.path)),
                Set([mainContent.path, externalContent.path])
            )
            XCTAssertEqual(directories, directories.sorted { $0.path < $1.path })
        }
    }

    func testAcceptsAppSpecificWorkshopDirectoryAsCustomRoot() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let directContent = temporaryDirectory
                .appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true)
            try createDirectory(directContent)

            let directories = SteamLibraryLocator(
                defaultSteamRoot: temporaryDirectory.appendingPathComponent("Missing Steam", isDirectory: true)
            ).discoverWorkshopContentDirectories(customRoots: [directContent])

            XCTAssertEqual(directories.map(\.path), [directContent.path])
        }
    }

    func testDiscoversAccountSubscriptionLedgersNewestFirst() throws {
        try withTemporaryDirectory { temporaryDirectory in
            let older = temporaryDirectory.appendingPathComponent(
                "userdata/100/ugc/431960_subscriptions.vdf"
            )
            let newer = temporaryDirectory.appendingPathComponent(
                "userdata/200/ugc/431960_subscriptions.vdf"
            )
            try writeUTF8("older", to: older)
            try writeUTF8("newer", to: newer)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 100)],
                ofItemAtPath: older.path
            )
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 200)],
                ofItemAtPath: newer.path
            )

            let files = SteamLibraryLocator(defaultSteamRoot: temporaryDirectory)
                .discoverWorkshopSubscriptionFileURLs()

            XCTAssertEqual(
                files.map {
                    $0.deletingLastPathComponent()
                        .deletingLastPathComponent()
                        .lastPathComponent
                },
                ["200", "100"]
            )
        }
    }

    private func wallpaperContentDirectory(in libraryRoot: URL) -> URL {
        libraryRoot.appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true)
    }
}
