import Foundation

/// Builds the editable starter playlists shown by macOS's wallpaper picker.
/// They are persisted like user playlists and are seeded only for a genuinely
/// new playlist library. Later seed versions may rename recognizable legacy
/// starters but never recreate one the user deleted.
enum MacOSDefaultPlaylistFactory {
    static let currentSeedVersion = 3
    private static let aerialCollections = [
        (tag: "Landscape", name: "Landscapes"),
        (tag: "Cityscape", name: "Cityscapes"),
        (tag: "Underwater", name: "Underwater"),
        (tag: "Earth", name: "Earth"),
        (tag: "Mac", name: "Motion"),
    ]
    private static let legacyNames: [String: (name: String, itemIDPrefix: String)] = [
        "Shuffle All": ("Aerials", "macos-aerial:"),
        "Shuffle Landscape": ("Landscapes", "macos-aerial:"),
        "Shuffle Cityscape": ("Cityscapes", "macos-aerial:"),
        "Shuffle Underwater": ("Underwater", "macos-aerial:"),
        "Shuffle Earth": ("Earth", "macos-aerial:"),
        "Shuffle Mac": ("Motion", "macos-aerial:"),
        "macOS Landscapes": ("Landscapes", "macos-aerial:"),
        "macOS Cityscapes": ("Cityscapes", "macos-aerial:"),
        "macOS Underwater": ("Underwater", "macos-aerial:"),
        "macOS Earth": ("Earth", "macos-aerial:"),
        "macOS Motion": ("Motion", "macos-aerial:"),
        "macOS Pictures": ("Pictures", "macos"),
        "macOS Dynamic Wallpapers": ("Dynamic Wallpapers", "macos"),
    ]

    static func makePlaylists(projects: [WallpaperProject]) -> [WallpaperPlaylist] {
        let macOSProjects = projects.filter { $0.sourceHint == .macOS && $0.canApply }
        let aerials = macOSProjects.filter { $0.id.hasPrefix("macos-aerial:") }
        var playlists: [WallpaperPlaylist] = []

        appendPlaylist(name: "Aerials", projects: aerials, to: &playlists)
        for collection in aerialCollections {
            appendPlaylist(
                name: collection.name,
                projects: aerials.filter { project in
                    project.tags.contains {
                        $0.caseInsensitiveCompare(collection.tag) == .orderedSame
                    }
                },
                to: &playlists
            )
        }

        appendPlaylist(
            name: "Pictures",
            projects: macOSProjects.filter { $0.kind == .image },
            to: &playlists
        )
        appendPlaylist(
            name: "Dynamic Wallpapers",
            projects: macOSProjects.filter { project in
                !project.id.hasPrefix("macos-aerial:")
                    && project.tags.contains { $0.caseInsensitiveCompare("Dynamic") == .orderedSame }
            },
            to: &playlists
        )
        return playlists
    }

    /// Renames only recognizable v1/v2 starter playlists. Exact legacy names,
    /// shuffled playback, and macOS-owned items keep unrelated user playlists
    /// out of this best-effort migration.
    static func migrateLegacyNames(in playlists: [WallpaperPlaylist]) -> [WallpaperPlaylist] {
        playlists.map { playlist in
            guard playlist.playbackOrder == .shuffled,
                  !playlist.items.isEmpty,
                  let migration = legacyNames[playlist.name],
                  playlist.items.allSatisfy({
                      $0.wallpaperID.hasPrefix(migration.itemIDPrefix)
                  })
            else { return playlist }

            var migrated = playlist
            migrated.name = migration.name
            return migrated
        }
    }

    private static func appendPlaylist(
        name: String,
        projects: [WallpaperProject],
        to playlists: inout [WallpaperPlaylist]
    ) {
        let sortedIDs = Array(Set(projects.map(\.id))).sorted()
        guard !sortedIDs.isEmpty else { return }
        playlists.append(
            WallpaperPlaylist(
                name: name,
                items: sortedIDs.map { WallpaperPlaylistItem(wallpaperID: $0) },
                playbackOrder: .shuffled
            )
        )
    }
}
