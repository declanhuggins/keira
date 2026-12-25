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
            }
            try write("original")
            try download.commit(staging, id: id, kind: .scene)
            let result = LibraryScanner().scan(workshopContentDirectories: [], customRoots: [paths.importedWallpapersRoot],
                                               bundledProjectDirectory: nil)
            XCTAssertEqual(result.projects.map(\.workshopID), [id])
            let destination = paths.importedWallpapersRoot.appendingPathComponent(id)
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

    func testWorkshopManifestFromPublicDetailsIsLossless() throws {
        let value = "15007831250829358683"
        for field in [value, "\"\(value)\""] {
            let data = """
            {"response":{"publishedfiledetails":[{"result":1,"publishedfileid":"\(id)",
            "consumer_app_id":431960,"hcontent_file":\(field),"tags":[{"tag":"Video"}]}]}}
            """
            XCTAssertEqual(try SteamWorkshopAPIClient.decodeDetails(data: Data(data.utf8)).manifestID, UInt64(value))
        }
    }
}
