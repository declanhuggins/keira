import Foundation
import XCTest
@testable import Keira

final class WallpaperFavoritesPersistenceTests: XCTestCase {
    func testMissingFileLoadsEmptyAndRoundTripsStableProjectIDs() throws {
        try withTemporaryDirectory { root in
            let persistence = WallpaperFavoritesPersistence(
                fileURL: root.appendingPathComponent("nested/favorites.json")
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
            let fileURL = root.appendingPathComponent("favorites.json")
            try writeUTF8(
                #"{"schemaVersion":99,"projectIDs":["old"]}"#,
                to: fileURL
            )
            XCTAssertEqual(
                try WallpaperFavoritesPersistence(fileURL: fileURL).load(),
                []
            )
        }
    }

    func testLoadsLegacyFallbackButSavesOnlyCanonicalFile() throws {
        try withTemporaryDirectory { root in
            let canonicalURL = root.appendingPathComponent("current/Keira/favorites.json")
            let legacyURL = root.appendingPathComponent("KEIRA/favorites.json")
            try writeUTF8(
                #"{"schemaVersion":1,"projectIDs":["legacy"]}"#,
                to: legacyURL
            )
            let persistence = WallpaperFavoritesPersistence(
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
    func testStoreFavoriteTogglePersistsBeforeReturning() throws {
        try withTemporaryDirectory { root in
            let favorites = WallpaperFavoritesPersistence(
                fileURL: root.appendingPathComponent("favorites.json")
            )
            let suiteName = "Keira.FavoritesTests.\(UUID().uuidString)"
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
                favoritesPersistence: favorites
            )
            let project = WallpaperProject(
                id: "favorite-me",
                directoryURL: root.appendingPathComponent("project", isDirectory: true),
                title: "Favorite Me",
                kind: .image
            )

            store.toggleFavorite(project)
            XCTAssertTrue(store.isFavorite(project))
            XCTAssertEqual(try favorites.load(), [project.id])

            store.toggleFavorite(project)
            XCTAssertFalse(store.isFavorite(project))
            XCTAssertEqual(try favorites.load(), [])
        }
    }
}
