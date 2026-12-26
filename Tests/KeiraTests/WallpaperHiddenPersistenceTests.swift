import Foundation
import XCTest
@testable import Keira

final class WallpaperHiddenPersistenceTests: XCTestCase {
    func testMissingFileLoadsEmptyAndRoundTripsStableProjectIDs() throws {
        try withTemporaryDirectory { root in
            let persistence = WallpaperHiddenPersistence(
                fileURL: root.appendingPathComponent("nested/hidden.json")
            )
            XCTAssertEqual(try persistence.load(), [])

            let expected: Set<String> = ["workshop:42", "/local/project"]
            try persistence.save(expected)

            XCTAssertEqual(try persistence.load(), expected)
            let encoded = try Data(contentsOf: persistence.fileURL)
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: encoded) as? [String: Any]
            )
            XCTAssertEqual(
                object["projectIDs"] as? [String],
                ["/local/project", "workshop:42"]
            )
        }
    }

    func testUnsupportedSchemaFailsClosed() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("hidden.json")
            try writeUTF8(
                #"{"schemaVersion":99,"projectIDs":["old"]}"#,
                to: fileURL
            )
            XCTAssertEqual(
                try WallpaperHiddenPersistence(fileURL: fileURL).load(),
                []
            )
        }
    }

    func testLoadsLegacyFallbackButSavesOnlyCanonicalFile() throws {
        try withTemporaryDirectory { root in
            let canonicalURL = root.appendingPathComponent("current/Keira/hidden.json")
            let legacyURL = root.appendingPathComponent("KEIRA/hidden.json")
            try writeUTF8(
                #"{"schemaVersion":1,"projectIDs":["legacy"]}"#,
                to: legacyURL
            )
            let persistence = WallpaperHiddenPersistence(
                fileURL: canonicalURL,
                fallbackFileURL: legacyURL
            )

            XCTAssertEqual(try persistence.load(), ["legacy"])
            try persistence.save(["canonical"])
            XCTAssertTrue(FileManager.default.fileExists(atPath: canonicalURL.path))
            XCTAssertEqual(try persistence.load(), ["canonical"])
        }
    }

    @MainActor
    func testStoreHideTogglePersistsBeforeReturning() throws {
        try withTemporaryDirectory { root in
            let hidden = WallpaperHiddenPersistence(
                fileURL: root.appendingPathComponent("hidden.json")
            )
            let suiteName = "Keira.HiddenTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = WallpaperStore(
                settings: UserSettings(defaults: defaults),
                propertyPersistence: WallpaperPropertyPersistence(
                    fileURL: root.appendingPathComponent("properties.json")
                ),
                applicationRulesPersistence: ApplicationRulesPersistence(
                    fileURL: root.appendingPathComponent("rules.json")
                ),
                favoritesPersistence: WallpaperFavoritesPersistence(
                    fileURL: root.appendingPathComponent("favorites.json")
                ),
                hiddenPersistence: hidden,
                playlistPersistence: PlaylistPersistence(
                    fileURL: root.appendingPathComponent("playlists.json")
                )
            )
            let project = WallpaperProject(
                id: "hide-me",
                directoryURL: root.appendingPathComponent("project", isDirectory: true),
                title: "Hide Me",
                kind: .image
            )

            store.toggleHidden(project)
            XCTAssertTrue(store.isHidden(project))
            XCTAssertEqual(try hidden.load(), [project.id])

            store.toggleHidden(project)
            XCTAssertFalse(store.isHidden(project))
            XCTAssertEqual(try hidden.load(), [])
        }
    }

    @MainActor
    func testPlaylistSelectionCanDriveInspectorForHiddenProject() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let projectDirectory = library.appendingPathComponent(
                "hidden-playlist-item",
                isDirectory: true
            )
            try createDirectory(projectDirectory)
            try writeJSON(
                [
                    "title": "Hidden Playlist Item",
                    "type": "video",
                    "file": "wallpaper.mp4",
                    "contentrating": "Everyone",
                ],
                to: projectDirectory.appendingPathComponent("project.json")
            )
            try writeUTF8("video", to: projectDirectory.appendingPathComponent("wallpaper.mp4"))

            let projectID = projectDirectory.standardizedFileURL
                .resolvingSymlinksInPath().path
            let hidden = WallpaperHiddenPersistence(
                fileURL: root.appendingPathComponent("hidden.json")
            )
            try hidden.save([projectID])

            let suiteName = "Keira.HiddenPlaylistSelectionTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let settings = UserSettings(defaults: defaults)
            settings.addLibraryRoot(library)
            let store = WallpaperStore(
                settings: settings,
                propertyPersistence: WallpaperPropertyPersistence(
                    fileURL: root.appendingPathComponent("properties.json")
                ),
                applicationRulesPersistence: ApplicationRulesPersistence(
                    fileURL: root.appendingPathComponent("rules.json")
                ),
                favoritesPersistence: WallpaperFavoritesPersistence(
                    fileURL: root.appendingPathComponent("favorites.json")
                ),
                hiddenPersistence: hidden,
                playlistPersistence: PlaylistPersistence(
                    fileURL: root.appendingPathComponent("playlists.json")
                )
            )
            await store.refreshAndWait()

            let project = try XCTUnwrap(store.project(withID: projectID))
            XCTAssertTrue(store.isHidden(project))
            XCTAssertFalse(store.visibleProjects.contains { $0.id == projectID })

            store.selectFromPlaylist(project: project)

            XCTAssertEqual(store.selectedProject?.id, projectID)
            XCTAssertEqual(store.selectedProjectID, projectID)
            XCTAssertEqual(store.selectedProjectIDs, [projectID])
            XCTAssertNil(store.selectedVisibleProjectIndex)
        }
    }
}
