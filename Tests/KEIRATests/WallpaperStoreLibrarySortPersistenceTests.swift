import Foundation
import XCTest

@testable import KEIRA

final class WallpaperStoreLibrarySortPersistenceTests: XCTestCase {
    @MainActor
    func testStoreRestoresAndPersistsLibrarySortOrder() async throws {
        try await withTemporaryDirectory { root in
            let suiteName = "KEIRA.LibrarySortPersistenceTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let library = root.appendingPathComponent("library", isDirectory: true)
            try createDirectory(library)

            let settings = UserSettings(defaults: defaults)
            settings.automaticallyRefresh = false
            settings.addLibraryRoot(library)
            settings.librarySortField = .dateSubscribed
            settings.librarySortDirection = .descending

            let store = WallpaperStore(
                settings: settings,
                propertyPersistence: WallpaperPropertyPersistence(
                    fileURL: root.appendingPathComponent("properties.json")
                ),
                presentationPersistence: WallpaperPresentationPersistence(
                    fileURL: root.appendingPathComponent("presentation.json")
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
                )
            )
            await store.refreshAndWait()

            XCTAssertEqual(store.libraryQuery.sortField, .dateSubscribed)
            XCTAssertEqual(store.libraryQuery.sortDirection, .descending)

            var updatedQuery = store.libraryQuery
            updatedQuery.sortField = .size
            updatedQuery.sortDirection = .ascending
            store.libraryQuery = updatedQuery

            let reloaded = UserSettings(defaults: defaults)
            XCTAssertEqual(reloaded.librarySortField, .size)
            XCTAssertEqual(reloaded.librarySortDirection, .ascending)
        }
    }
}
