import Foundation
import XCTest
@testable import Keira

final class QuickPlaylistCreationFlowTests: XCTestCase {
    @MainActor
    func testCreatePlaylistAPICreatesFirstPlaylistWithSelectedWallpapers() throws {
        try withTemporaryDirectory { root in
            let persistence = PlaylistPersistence(
                fileURL: root.appendingPathComponent("playlists.json")
            )
            let suiteName = "Keira.QuickPlaylistCreationFlowTests.\(UUID().uuidString)"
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
                playlistPersistence: persistence
            )

            let createdID = store.createPlaylist(
                name: "First Playlist",
                projectIDs: ["wallpaper-three", "wallpaper-one", "wallpaper-two"]
            )

            let playlist = try XCTUnwrap(store.playlists.first)
            XCTAssertEqual(store.playlists.count, 1)
            XCTAssertEqual(playlist.id, createdID)
            XCTAssertEqual(playlist.name, "First Playlist")
            XCTAssertEqual(
                playlist.items.map(\.wallpaperID),
                ["wallpaper-three", "wallpaper-one", "wallpaper-two"]
            )
            XCTAssertEqual(try persistence.load().playlists, [playlist])
        }
    }
}
