import Foundation
import XCTest
@testable import Keira

final class WorkshopDownloadTests: XCTestCase {
    private let id = "123456789"

    func testValidProjectIsScannedAndExistingCopySurvives() throws {
        try withTemporaryDirectory { root in
            let paths = KeiraFileSystemPaths(homeDirectory: root.resolvingSymlinksInPath())
            let download = WorkshopDownload(paths: paths)
            let staging = paths.homeDirectory.appendingPathComponent(id)
            func write(_ value: String) throws {
                try writeJSON(["type": "scene", "file": "scene.json", "title": "Example", "contentrating": "Everyone"],
                              to: staging.appendingPathComponent("project.json"))
                try writeUTF8(value, to: staging.appendingPathComponent("scene.pkg"))
                try writeUTF8("metadata", to: staging.appendingPathComponent(".DepotDownloader/info"))
            }
            try write("original")
            try download.commit(staging, id: id, kind: .scene)
            let result = LibraryScanner().scan(workshopContentDirectories: [], customRoots: [paths.importedWallpapersRoot],
                                               bundledProjectDirectory: nil)
            XCTAssertEqual(result.projects.map(\.workshopID), [id])
            let destination = paths.importedWallpapersRoot.appendingPathComponent(id)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent(".DepotDownloader").path))
            try write("replacement")
            XCTAssertThrowsError(try download.commit(staging, id: id, kind: .scene))
            XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("scene.pkg"), encoding: .utf8), "original")
        }
    }

    func testIncompleteMismatchedExecutableAndSymlinkProjectsNeverPublish() throws {
        try withTemporaryDirectory { root in
            let paths = KeiraFileSystemPaths(homeDirectory: root.resolvingSymlinksInPath())
            let download = WorkshopDownload(paths: paths)
            let staging = paths.homeDirectory.appendingPathComponent(id)
            func manifest(_ type: String, _ workshopID: String) throws {
                try writeJSON(["type": type, "file": "video.mp4", "workshopid": workshopID],
                              to: staging.appendingPathComponent("project.json"))
            }
            try manifest("video", id)
            XCTAssertThrowsError(try download.commit(staging, id: id, kind: .video))
            try writeUTF8("movie", to: staging.appendingPathComponent("video.mp4"))
            try manifest("application", id)
            XCTAssertThrowsError(try download.commit(staging, id: id, kind: .application))
            try manifest("video", "12345")
            XCTAssertThrowsError(try download.commit(staging, id: id, kind: .video))
            try manifest("video", id)
            XCTAssertThrowsError(try download.commit(staging, id: id, kind: .web))
            try FileManager.default.createSymbolicLink(at: staging.appendingPathComponent("unrelated"), withDestinationURL: root)
            XCTAssertThrowsError(try download.commit(staging, id: id, kind: .video))
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.importedWallpapersRoot.path))
        }
    }

    func testPublicDownloadEligibility() throws {
        func supports(_ type: String, app: Int = 431960) throws -> Bool {
            let json = """
            {"response":{"publishedfiledetails":[{"result":1,"publishedfileid":"\(id)",
            "consumer_app_id":\(app),"tags":[{"tag":"\(type)"}]}]}}
            """
            return WorkshopDownload.supports(try SteamWorkshopAPIClient.decodeDetails(data: Data(json.utf8)))
        }
        XCTAssertTrue(try supports("Scene"))
        XCTAssertTrue(try supports("Video"))
        XCTAssertTrue(try supports("Web"))
        XCTAssertFalse(try supports("Application"))
        XCTAssertFalse(try supports("Asset"))
        XCTAssertFalse(try supports("Video", app: 123))
    }

    func testSignInRefreshAndProgressUseOnlyStructuredData() {
        var parser = WorkshopDownloadOutput()
        for message in ["Use the Steam Mobile App to sign in with this QR code:", "The QR code has changed:"] {
            XCTAssertNil(parser.consume(message))
            let row = "██" + String(repeating: " ", count: 72)
            for _ in 0..<36 { XCTAssertNil(parser.consume(row)) }
            guard case .scan(let matrix) = parser.consume(row) else { return XCTFail("Missing matrix") }
            XCTAssertEqual(matrix.count, 37)
            XCTAssertEqual(matrix.first?.first, true)
            XCTAssertEqual(matrix.first?.last, false)
        }
        XCTAssertEqual(parser.consume("Got AppInfo for 431960"), .downloading(nil))
        XCTAssertEqual(parser.consume(" 46.53% project.json"), .downloading(46))
        XCTAssertNil(parser.consume("not a percentage"))
        XCTAssertFalse(parser.finished)
        XCTAssertNil(parser.consume("Total downloaded: 1100 bytes"))
        XCTAssertTrue(parser.finished)
    }

    @MainActor
    func testInstallRequiresConsentAndRejectsUnverifiedBinary() async throws {
        try await withTemporaryDirectory { root in
            let paths = KeiraFileSystemPaths(homeDirectory: root.resolvingSymlinksInPath())
            let helper = WorkshopDownloadHelper(paths: paths)
            XCTAssertFalse(helper.installed)
            do { _ = try await helper.executable(allowInstall: false); XCTFail("Missing helper accepted") }
            catch { XCTAssertEqual(error as? WorkshopDownloadError, .helper) }
            for arch in ["arm64", "x64"] {
                let tool = paths.applicationSupportRoot.appendingPathComponent("Tools/DepotDownloader-3.4.0-\(arch)/DepotDownloader")
                try writeUTF8("unexpected", to: tool)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
            }
            XCTAssertTrue(helper.installed)
            do { _ = try await helper.executable(allowInstall: false); XCTFail("Unexpected executable accepted") }
            catch { XCTAssertEqual(error as? WorkshopDownloadError, .helper) }
        }
    }
}
