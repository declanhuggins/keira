import Foundation
import XCTest

@testable import Keira

final class WallpaperStoreContentSafetyTests: XCTestCase {
    @MainActor
    func testMatureContentIsHiddenGloballyUntilPreferenceIsEnabled() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let everyoneID = try makeProject(
                in: library,
                name: "everyone",
                rating: "Everyone"
            )
            let questionableID = try makeProject(
                in: library,
                name: "questionable",
                rating: "Questionable"
            )
            let matureID = try makeProject(
                in: library,
                name: "mature",
                rating: "Mature"
            )

            let suiteName = "Keira.ContentSafetyTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let settings = UserSettings(defaults: defaults)
            settings.automaticallyRefresh = false
            settings.includesMacOSWallpapers = false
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
                hiddenPersistence: WallpaperHiddenPersistence(
                    fileURL: root.appendingPathComponent("hidden.json")
                ),
                playlistPersistence: PlaylistPersistence(
                    fileURL: root.appendingPathComponent("playlists.json")
                ),
                macOSWallpaperDiscoverer: { [] }
            )
            await store.refreshAndWait()

            XCTAssertFalse(settings.showsMatureContent)
            XCTAssertEqual(store.libraryQuery.selectedContentRatings, [.everyone])
            XCTAssertTrue(store.visibleProjects.contains { $0.id == everyoneID })
            XCTAssertFalse(store.visibleProjects.contains { $0.id == questionableID })
            XCTAssertFalse(store.visibleProjects.contains { $0.id == matureID })
            XCTAssertNil(store.project(withID: questionableID))
            XCTAssertNil(store.project(withID: matureID))

            settings.showsMatureContent = true
            store.contentSafetySettingsDidChange()

            XCTAssertTrue(store.libraryQuery.selectedContentRatings.isEmpty)
            XCTAssertTrue(store.visibleProjects.contains { $0.id == questionableID })
            XCTAssertTrue(store.visibleProjects.contains { $0.id == matureID })
            XCTAssertEqual(store.project(withID: matureID)?.contentRating, .mature)

            settings.showsMatureContent = false
            store.contentSafetySettingsDidChange()

            let matureProject = try XCTUnwrap(
                store.projects.first { $0.id == matureID }
            )
            store.apply(project: matureProject, remember: true)
            XCTAssertEqual(store.libraryQuery.selectedContentRatings, [.everyone])
            XCTAssertFalse(store.visibleProjects.contains { $0.id == matureID })
            XCTAssertNil(store.project(withID: matureID))
            XCTAssertEqual(store.applyLifecycle.projectID, matureID)
            XCTAssertTrue(
                store.notice?.message.contains("Hide mature content") == true
            )
        }
    }

    private func makeProject(
        in library: URL,
        name: String,
        rating: String
    ) throws -> String {
        let directory = library.appendingPathComponent(name, isDirectory: true)
        try createDirectory(directory)
        try writeJSON(
            [
                "title": name,
                "type": "video",
                "file": "wallpaper.mp4",
                "contentrating": rating,
            ],
            to: directory.appendingPathComponent("project.json")
        )
        try writeUTF8(
            "video",
            to: directory.appendingPathComponent("wallpaper.mp4")
        )
        return directory.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
