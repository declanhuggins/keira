import Foundation
import XCTest
@testable import KEIRA

final class MacOSDefaultPlaylistFactoryTests: XCTestCase {
    func testBuildsEditableAerialCollectionsAndImageCollection() throws {
        try withTemporaryDirectory { root in
            func project(
                id: String,
                title: String,
                kind: WallpaperKind,
                tags: [String]
            ) throws -> WallpaperProject {
                let entry = root.appendingPathComponent("\(title).\(kind == .video ? "mov" : "png")")
                try Data("media".utf8).write(to: entry)
                return WallpaperProject(
                    id: id,
                    directoryURL: root,
                    title: title,
                    kind: kind,
                    entryURL: entry,
                    contentRating: .everyone,
                    tags: tags,
                    sourceHint: .macOS
                )
            }
            let projects = [
                try project(
                    id: "macos-aerial:landscape",
                    title: "Landscape",
                    kind: .video,
                    tags: ["Aerial", "Landscape", "Dynamic"]
                ),
                try project(
                    id: "macos-aerial:underwater",
                    title: "Underwater",
                    kind: .video,
                    tags: ["Aerial", "Underwater", "Dynamic"]
                ),
                try project(
                    id: "macos-picture:big-sur",
                    title: "Big Sur",
                    kind: .image,
                    tags: ["Pictures"]
                ),
            ]

            let playlists = MacOSDefaultPlaylistFactory.makePlaylists(projects: projects)

            XCTAssertEqual(
                playlists.map(\.name),
                ["Aerials", "Landscapes", "Underwater", "Pictures"]
            )
            XCTAssertTrue(playlists.allSatisfy { $0.playbackOrder == .shuffled })
            XCTAssertEqual(playlists.first?.items.count, 2)
            XCTAssertEqual(playlists.last?.items.map(\.wallpaperID), ["macos-picture:big-sur"])
        }
    }

    func testMigratesOnlyRecognizableLegacyAerialPlaylistNames() {
        let aerialItem = WallpaperPlaylistItem(wallpaperID: "macos-aerial:landscape")
        let legacyID = UUID()
        let playlists = [
            WallpaperPlaylist(
                id: legacyID,
                name: "Shuffle All",
                items: [aerialItem],
                playbackOrder: .shuffled
            ),
            WallpaperPlaylist(
                name: "Shuffle Landscape",
                items: [aerialItem],
                playbackOrder: .sequential
            ),
            WallpaperPlaylist(
                name: "Shuffle Underwater",
                items: [WallpaperPlaylistItem(wallpaperID: "workshop:custom")],
                playbackOrder: .shuffled
            ),
            WallpaperPlaylist(
                name: "My Aerial Mix",
                items: [aerialItem],
                playbackOrder: .shuffled
            ),
            WallpaperPlaylist(
                name: "macOS Landscapes",
                items: [aerialItem],
                playbackOrder: .shuffled
            ),
            WallpaperPlaylist(
                name: "macOS Pictures",
                items: [WallpaperPlaylistItem(wallpaperID: "macos-picture:big-sur")],
                playbackOrder: .shuffled
            ),
            WallpaperPlaylist(
                name: "macOS Dynamic Wallpapers",
                items: [WallpaperPlaylistItem(wallpaperID: "macos:/System/dynamic.mov")],
                playbackOrder: .shuffled
            ),
            WallpaperPlaylist(
                name: "macOS Pictures",
                items: [WallpaperPlaylistItem(wallpaperID: "workshop:custom")],
                playbackOrder: .shuffled
            ),
        ]

        let migrated = MacOSDefaultPlaylistFactory.migrateLegacyNames(in: playlists)

        XCTAssertEqual(migrated.map(\.name), [
            "Aerials", "Shuffle Landscape", "Shuffle Underwater", "My Aerial Mix",
            "Landscapes", "Pictures", "Dynamic Wallpapers", "macOS Pictures",
        ])
        XCTAssertEqual(migrated.first?.id, legacyID)
        XCTAssertEqual(migrated.first?.items, [aerialItem])
    }
}
