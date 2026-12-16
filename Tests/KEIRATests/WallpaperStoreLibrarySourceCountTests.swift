import Foundation
import XCTest
@testable import KEIRA

final class WallpaperStoreLibrarySourceCountTests: XCTestCase {
    @MainActor
    func testSelectedSourceCountIgnoresSearchAndRefinementFilters() async throws {
        try await withTemporaryDirectory { root in
            let library = root.appendingPathComponent("library", isDirectory: true)
            let sceneID = try makeProject(in: library, name: "scene", kind: .scene)
            let webID = try makeProject(in: library, name: "web", kind: .web)
            _ = try makeProject(in: library, name: "video", kind: .video)
            let hiddenVideoID = try makeProject(
                in: library,
                name: "hidden-video",
                kind: .video
            )

            let favorites = WallpaperFavoritesPersistence(
                fileURL: root.appendingPathComponent("favorites.json")
            )
            try favorites.save([sceneID])
            let hidden = WallpaperHiddenPersistence(
                fileURL: root.appendingPathComponent("hidden.json")
            )
            try hidden.save([hiddenVideoID])

            let suiteName = "KEIRA.LibrarySourceCountTests.\(UUID().uuidString)"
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
                favoritesPersistence: favorites,
                hiddenPersistence: hidden,
                playlistPersistence: PlaylistPersistence(
                    fileURL: root.appendingPathComponent("playlists.json")
                )
            )
            await store.refreshAndWait()

            let unhiddenCount = store.projects.count {
                store.isContentVisible($0) && !store.isHidden($0)
            }
            XCTAssertEqual(store.selectedLibrarySourceProjectCount, unhiddenCount)

            store.libraryQuery = LibraryQuery(selectedKinds: [.scene])
            XCTAssertTrue(store.visibleProjects.allSatisfy { $0.kind == .scene })
            XCTAssertTrue(store.visibleProjects.contains { $0.id == sceneID })
            XCTAssertEqual(store.selectedLibrarySourceProjectCount, unhiddenCount)

            store.searchText = UUID().uuidString
            XCTAssertTrue(store.visibleProjects.isEmpty)
            XCTAssertEqual(store.selectedLibrarySourceProjectCount, unhiddenCount)
            store.searchText = ""

            store.libraryFilter = .favorites
            XCTAssertEqual(store.selectedLibrarySourceProjectCount, 1)
            XCTAssertEqual(store.visibleProjects.map(\.id), [sceneID])

            store.libraryFilter = .hidden
            XCTAssertEqual(store.selectedLibrarySourceProjectCount, 1)
            XCTAssertTrue(store.visibleProjects.isEmpty)

            store.libraryQuery = LibraryQuery(selectedKinds: [.video])
            XCTAssertEqual(store.visibleProjects.map(\.id), [hiddenVideoID])

            store.libraryQuery = LibraryQuery(selectedKinds: [.scene])
            store.libraryFilter = .video
            let unhiddenVideoCount = store.projects.count {
                store.isContentVisible($0) && !store.isHidden($0) && $0.kind == .video
            }
            XCTAssertEqual(store.selectedLibrarySourceProjectCount, unhiddenVideoCount)
            XCTAssertTrue(store.visibleProjects.isEmpty)

            let playlist = WallpaperPlaylist(
                name: "Mixed Source",
                items: [sceneID, webID, hiddenVideoID, "missing"].map {
                    WallpaperPlaylistItem(wallpaperID: $0)
                }
            )
            XCTAssertTrue(store.savePlaylist(playlist))
            store.selectLibraryPlaylist(playlist.id)

            XCTAssertEqual(store.selectedLibrarySourceProjectCount, 2)
            XCTAssertEqual(store.visibleProjects.map(\.id), [sceneID])
        }
    }

    private func makeProject(
        in library: URL,
        name: String,
        kind: WallpaperKind
    ) throws -> String {
        let directory = library.appendingPathComponent(name, isDirectory: true)
        try createDirectory(directory)
        let entryName: String
        switch kind {
        case .scene: entryName = "scene.json"
        case .web: entryName = "wallpaper.html"
        case .video: entryName = "wallpaper.mp4"
        case .image: entryName = "wallpaper.png"
        case .application: entryName = "wallpaper.app"
        case .unknown: entryName = "wallpaper.dat"
        }
        try writeJSON(
            [
                "title": name,
                "type": kind.rawValue,
                "file": entryName,
                "contentrating": "Everyone",
            ],
            to: directory.appendingPathComponent("project.json")
        )
        try writeUTF8("payload", to: directory.appendingPathComponent(entryName))
        return directory.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
