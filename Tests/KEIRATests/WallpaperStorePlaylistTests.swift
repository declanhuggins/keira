import Foundation
import XCTest
@testable import KEIRA

final class WallpaperStorePlaylistTests: XCTestCase {
    @MainActor
    func testStoreCreatesEditsAndDeletesPersistedPlaylist() throws {
        try withTemporaryDirectory { root in
            let playlistPersistence = PlaylistPersistence(
                fileURL: root.appendingPathComponent("playlists.json")
            )
            let suiteName = "KEIRA.PlaylistStoreTests.\(UUID().uuidString)"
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
                playlistPersistence: playlistPersistence
            )
            var playlist = WallpaperPlaylist(
                name: "Evening",
                items: [WallpaperPlaylistItem(wallpaperID: "alpha")],
                rotationInterval: 600
            )

            XCTAssertTrue(store.savePlaylist(playlist))
            XCTAssertEqual(store.playlists, [playlist])
            XCTAssertEqual(try playlistPersistence.load().playlists, [playlist])

            playlist.name = "Late Evening"
            playlist.playbackOrder = .shuffled
            XCTAssertTrue(store.savePlaylist(playlist))
            XCTAssertEqual(store.playlists.first?.name, "Late Evening")
            XCTAssertEqual(store.playlists.first?.playbackOrder, .shuffled)

            store.deletePlaylist(playlist.id)
            XCTAssertTrue(store.playlists.isEmpty)
            XCTAssertTrue(try playlistPersistence.load().playlists.isEmpty)
        }
    }

    @MainActor
    func testStoreRejectsBlankPlaylistNameWithoutOverwritingFile() throws {
        try withTemporaryDirectory { root in
            let playlistPersistence = PlaylistPersistence(
                fileURL: root.appendingPathComponent("playlists.json")
            )
            let suiteName = "KEIRA.PlaylistStoreTests.\(UUID().uuidString)"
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
                playlistPersistence: playlistPersistence
            )

            XCTAssertFalse(store.savePlaylist(WallpaperPlaylist(name: "  ")))
            XCTAssertFalse(FileManager.default.fileExists(atPath: playlistPersistence.fileURL.path))
        }
    }

    @MainActor
    func testStoreDoesNotOverwriteFuturePlaylistSchema() throws {
        try withTemporaryDirectory { root in
            let fileURL = root.appendingPathComponent("playlists.json")
            let original = Data(
                """
                {
                  "schemaVersion": 99,
                  "playlists": [],
                  "rotationStates": []
                }
                """.utf8
            )
            try original.write(to: fileURL)
            let playlistPersistence = PlaylistPersistence(fileURL: fileURL)
            let suiteName = "KEIRA.PlaylistStoreTests.\(UUID().uuidString)"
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
                playlistPersistence: playlistPersistence
            )

            XCTAssertFalse(store.playlistsAreEditable)
            XCTAssertFalse(store.savePlaylist(WallpaperPlaylist(name: "Do Not Save")))
            XCTAssertEqual(try Data(contentsOf: fileURL), original)
        }
    }

    @MainActor
    func testPlaylistOrderPersistsAcrossRenameAndDragReorder() throws {
        try withTemporaryDirectory { root in
            let playlistPersistence = PlaylistPersistence(
                fileURL: root.appendingPathComponent("playlists.json")
            )
            let suiteName = "KEIRA.PlaylistStoreTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = WallpaperStore(
                settings: UserSettings(defaults: defaults),
                startsAutomatically: false,
                propertyPersistence: WallpaperPropertyPersistence(
                    fileURL: root.appendingPathComponent("properties.json")
                ),
                applicationRulesPersistence: ApplicationRulesPersistence(
                    fileURL: root.appendingPathComponent("rules.json")
                ),
                favoritesPersistence: WallpaperFavoritesPersistence(
                    fileURL: root.appendingPathComponent("favorites.json")
                ),
                playlistPersistence: playlistPersistence
            )
            var first = WallpaperPlaylist(name: "Zulu")
            let second = WallpaperPlaylist(name: "Alpha")
            let third = WallpaperPlaylist(name: "Middle")

            XCTAssertTrue(store.savePlaylist(first))
            XCTAssertTrue(store.savePlaylist(second))
            XCTAssertTrue(store.savePlaylist(third))
            XCTAssertEqual(store.playlists.map(\.id), [first.id, second.id, third.id])

            first.name = "Renamed"
            XCTAssertTrue(store.savePlaylist(first))
            XCTAssertEqual(store.playlists.map(\.id), [first.id, second.id, third.id])

            store.selectLibraryPlaylist(first.id)
            let cursor = PlaylistRotationState(playlistID: first.id, step: 4,
                                               selectedAt: Date(timeIntervalSince1970: 1234))
            store.replacePlaylistSnapshot(PlaylistLibrarySnapshot(
                playlists: store.playlists, activePlaylistID: first.id, rotationStates: [cursor]
            ))
            first.icon = .mountains
            XCTAssertTrue(store.savePlaylist(first))
            store.movePlaylists(fromOffsets: [0], toOffset: 3)
            XCTAssertEqual(store.selectedLibraryPlaylistID, first.id)
            let saved = try playlistPersistence.load()
            XCTAssertEqual(saved.playlists.last?.icon, .mountains)
            XCTAssertEqual(saved.activePlaylistID, first.id)
            XCTAssertEqual(saved.rotationStates, [cursor])
            XCTAssertEqual(store.playlists.map(\.id), [second.id, third.id, first.id])
            XCTAssertEqual(
                try playlistPersistence.load().playlists.map(\.id),
                [second.id, third.id, first.id]
            )

            store.movePlaylists(fromOffsets: [2], toOffset: 1)
            XCTAssertEqual(store.playlists.map(\.id), [second.id, first.id, third.id])
            store.movePlaylists(fromOffsets: [1], toOffset: 0)
            store.movePlaylists(fromOffsets: [0], toOffset: 1)
            store.movePlaylists(fromOffsets: [3], toOffset: 0)
            XCTAssertEqual(store.playlists.map(\.id), [first.id, second.id, third.id])
        }
    }

    @MainActor
    func testSelectingPlaylistIsIndependentFromPlaybackAndClearsForStandardCategory() throws {
        try withTemporaryDirectory { root in
            let playlistPersistence = PlaylistPersistence(
                fileURL: root.appendingPathComponent("playlists.json")
            )
            let suiteName = "KEIRA.PlaylistStoreTests.\(UUID().uuidString)"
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
                playlistPersistence: playlistPersistence
            )
            let playlist = WallpaperPlaylist(
                name: "Reference",
                items: [WallpaperPlaylistItem(wallpaperID: "alpha")]
            )
            XCTAssertTrue(store.savePlaylist(playlist))

            store.libraryFilter = .favorites
            store.selectLibraryPlaylist(playlist.id)

            XCTAssertEqual(store.libraryFilter, .all)
            XCTAssertEqual(store.selectedLibraryPlaylistID, playlist.id)
            XCTAssertNil(store.activePlaylistID)

            store.libraryFilter = .scene
            XCTAssertNil(store.selectedLibraryPlaylistID)
            XCTAssertEqual(store.libraryFilter, .scene)

            store.selectLibraryPlaylist(playlist.id)
            store.libraryFilter = .all
            XCTAssertNil(store.selectedLibraryPlaylistID)

            store.selectLibraryPlaylist(playlist.id)
            store.deletePlaylist(playlist.id)
            XCTAssertNil(store.selectedLibraryPlaylistID)
        }
    }
}
