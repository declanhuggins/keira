import Foundation
import XCTest
@testable import Keira

final class WallpaperStorePositionTitleTests: XCTestCase {
    @MainActor
    func testEmptyLibraryUsesNumericPositionTitle() throws {
        try withTemporaryDirectory { root in
            let suiteName = "Keira.PositionTitleTests.\(UUID().uuidString)"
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
                playlistPersistence: PlaylistPersistence(
                    fileURL: root.appendingPathComponent("playlists.json")
                )
            )

            XCTAssertTrue(store.visibleProjects.isEmpty)
            XCTAssertEqual(store.selectedProjectPositionTitle, "0 of 0")
        }
    }
}
