import Foundation
import XCTest
@testable import Keira

final class PlaylistPersistenceTests: XCTestCase {
    func testCollectionIconCompatibility() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var playlist = WallpaperPlaylist(name: "Test")
        let legacy = try encoder.encode(playlist)
        XCTAssertNil((try JSONSerialization.jsonObject(with: legacy) as? [String: Any])?["icon"])
        XCTAssertEqual(try decoder.decode(WallpaperPlaylist.self, from: legacy).icon, .stack)
        for icon in PlaylistIcon.allCases {
            playlist.icon = icon
            XCTAssertEqual(try decoder.decode(WallpaperPlaylist.self, from: encoder.encode(playlist)), playlist)
        }
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        json["icon"] = "unknown.future.symbol"
        let future = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(try decoder.decode(WallpaperPlaylist.self, from: future).icon, .stack)
    }

    func testSecondPrecisionSurvivesEditingAndReloading() throws {
        let duration = PlaylistDuration(90)
        XCTAssertEqual(duration.summary, "1m 30s")
        XCTAssertEqual(duration.updating(minutes: 0), 30)
        XCTAssertEqual(duration.updating(hours: 1), 3690)
        XCTAssertEqual(PlaylistDuration(60).updating(minutes: 0), 1)
        XCTAssertEqual(PlaylistDuration(1).updating(seconds: 0), 1)
        try withTemporaryDirectory { directory in
            let persistence = PlaylistPersistence(fileURL: directory.appendingPathComponent("playlists.json"))
            let window = PlaylistScheduleWindow(startMinuteOfDay: 60, endMinuteOfDay: 120,
                                                rotationInterval: duration.updating(seconds: 5))
            let playlist = WallpaperPlaylist(name: "Short", rotationInterval: duration.updating(minutes: 0),
                                             scheduleWindows: [window])
            try persistence.save(.init(playlists: [playlist]))
            let saved = try XCTUnwrap(persistence.load().playlists.first)
            XCTAssertEqual(PlaylistDuration(saved.rotationInterval).summary, "30s")
            XCTAssertEqual(saved.scheduleWindows.first?.rotationInterval, 65)
        }
    }

    func testMissingFileLoadsAsEmptyLibrary() throws {
        try withTemporaryDirectory { directory in
            let persistence = PlaylistPersistence(
                fileURL: directory.appendingPathComponent("nested/playlists.json")
            )

            XCTAssertEqual(try persistence.load(), .empty)
            XCTAssertFalse(persistence.hasStoredSnapshot)

            try persistence.save(.empty)
            XCTAssertTrue(persistence.hasStoredSnapshot)
            XCTAssertEqual(try persistence.load(), .empty)
        }
    }

    func testSaveAndLoadRoundTripPlaylistAndCursor() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("config/playlists.json")
            let persistence = PlaylistPersistence(fileURL: fileURL)
            let playlist = makePlaylist()
            let snapshot = PlaylistLibrarySnapshot(
                playlists: [playlist],
                activePlaylistID: playlist.id,
                rotationStates: [
                    PlaylistRotationState(
                        playlistID: playlist.id,
                        step: 42,
                        selectedAt: Date(timeIntervalSince1970: 1_700_000_000.125)
                    ),
                ]
            )

            try persistence.save(snapshot)

            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
            XCTAssertEqual(try persistence.load(), snapshot)
            let json = try String(contentsOf: fileURL, encoding: .utf8)
            XCTAssertTrue(json.contains("\"schemaVersion\" : 1"))
        }
    }

    func testFutureSchemaIsRejectedWithoutOverwritingIt() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("playlists.json")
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
            let persistence = PlaylistPersistence(fileURL: fileURL)

            XCTAssertThrowsError(try persistence.load()) { error in
                XCTAssertEqual(
                    error as? PlaylistPersistenceError,
                    .unsupportedSchemaVersion(99)
                )
            }
            XCTAssertEqual(try Data(contentsOf: fileURL), original)
        }
    }

    func testLegacyPlaylistWithoutScheduleWindowsStillLoads() throws {
        try withTemporaryDirectory { directory in
            let fileURL = directory.appendingPathComponent("playlists.json")
            let playlist = makePlaylist()
            let data = Data(
                """
                {
                  "schemaVersion": 1,
                  "playlists": [{
                    "id": "\(playlist.id.uuidString)",
                    "name": "Legacy",
                    "items": [],
                    "playbackOrder": "sequential",
                    "rotationInterval": 780,
                    "shuffleSeed": 7
                  }],
                  "rotationStates": []
                }
                """.utf8
            )
            try data.write(to: fileURL)

            let loaded = try PlaylistPersistence(fileURL: fileURL).load()
            XCTAssertEqual(loaded.playlists.first?.scheduleWindows, [])
            XCTAssertEqual(loaded.playlists.first?.rotationInterval, 780)
        }
    }

    func testOverlappingScheduleWindowsAreRejected() throws {
        try withTemporaryDirectory { directory in
            let persistence = PlaylistPersistence(
                fileURL: directory.appendingPathComponent("playlists.json")
            )
            var playlist = makePlaylist()
            playlist.scheduleWindows = [
                PlaylistScheduleWindow(
                    startMinuteOfDay: 8 * 60,
                    endMinuteOfDay: 16 * 60,
                    rotationInterval: 13 * 60
                ),
                PlaylistScheduleWindow(
                    startMinuteOfDay: 15 * 60,
                    endMinuteOfDay: 20 * 60,
                    rotationInterval: 60 * 60
                ),
            ]

            XCTAssertThrowsError(
                try persistence.save(PlaylistLibrarySnapshot(playlists: [playlist]))
            ) { error in
                guard case .invalidSnapshot(let reason) = error as? PlaylistPersistenceError else {
                    return XCTFail("Expected invalidSnapshot, got \(error)")
                }
                XCTAssertTrue(reason.contains("overlapping schedule"))
            }
        }
    }

    func testInvalidReferencesAndDuplicateIDsAreRejectedBeforeSave() throws {
        try withTemporaryDirectory { directory in
            let persistence = PlaylistPersistence(
                fileURL: directory.appendingPathComponent("playlists.json")
            )
            let playlist = makePlaylist()

            XCTAssertThrowsError(
                try persistence.save(
                    PlaylistLibrarySnapshot(
                        playlists: [playlist, playlist],
                        activePlaylistID: playlist.id
                    )
                )
            )

            XCTAssertThrowsError(
                try persistence.save(
                    PlaylistLibrarySnapshot(
                        playlists: [playlist],
                        activePlaylistID: UUID()
                    )
                )
            )

            XCTAssertFalse(FileManager.default.fileExists(atPath: persistence.fileURL.path))
        }
    }

    func testInvalidPlaylistContentIsRejected() throws {
        try withTemporaryDirectory { directory in
            let persistence = PlaylistPersistence(
                fileURL: directory.appendingPathComponent("playlists.json")
            )
            var playlist = makePlaylist()
            playlist.rotationInterval = 0

            XCTAssertThrowsError(
                try persistence.save(PlaylistLibrarySnapshot(playlists: [playlist]))
            ) { error in
                guard case .invalidSnapshot(let reason) = error as? PlaylistPersistenceError else {
                    return XCTFail("Expected invalidSnapshot, got \(error)")
                }
                XCTAssertTrue(reason.contains("rotation interval"))
            }
        }
    }

    func testLoadsLegacyFallbackWhenCanonicalFileIsMissing() throws {
        try withTemporaryDirectory { directory in
            let canonicalURL = directory.appendingPathComponent("current/Keira/playlists.json")
            let legacyURL = directory.appendingPathComponent("KEIRA/playlists.json")
            let snapshot = PlaylistLibrarySnapshot(playlists: [makePlaylist()])
            try PlaylistPersistence(fileURL: legacyURL).save(snapshot)

            let persistence = PlaylistPersistence(
                fileURL: canonicalURL,
                fallbackFileURL: legacyURL
            )
            XCTAssertEqual(try persistence.load(), snapshot)
        }
    }

    private func makePlaylist() -> WallpaperPlaylist {
        WallpaperPlaylist(
            id: UUID(uuidString: "30000000-0000-0000-0000-000000000001")!,
            name: "Evening",
            items: [
                WallpaperPlaylistItem(
                    id: UUID(uuidString: "40000000-0000-0000-0000-000000000001")!,
                    wallpaperID: "1234567890"
                ),
                WallpaperPlaylistItem(
                    id: UUID(uuidString: "40000000-0000-0000-0000-000000000002")!,
                    wallpaperID: "demo-web"
                ),
            ],
            playbackOrder: .shuffled,
            rotationInterval: 90,
            shuffleSeed: 12345
        )
    }
}
