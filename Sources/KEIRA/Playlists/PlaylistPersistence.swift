import Foundation

public enum PlaylistPersistenceError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedSchemaVersion(Int)
    case invalidSnapshot(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            "This collection file uses unsupported schema version \(version)."
        case .invalidSnapshot(let reason):
            "The collection file is invalid: \(reason)"
        }
    }
}

/// JSON persistence for playlists and rotation cursors. Calls are synchronous;
/// the owning store can place them on its preferred actor or task.
public struct PlaylistPersistence: Sendable {
    public static let currentSchemaVersion = 1

    public let fileURL: URL
    public let fallbackFileURL: URL?

    public init(fileURL: URL? = nil, fallbackFileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            self.fallbackFileURL = fallbackFileURL
        } else {
            self.fileURL = Self.defaultFileURL
            self.fallbackFileURL = nil
        }
    }

    public static var defaultFileURL: URL {
        KEIRAFileSystemPaths.current.applicationSupportRoot
            .appendingPathComponent("playlists.json", isDirectory: false)
    }

    /// A missing file represents a new, empty playlist library.
    public func load() throws -> PlaylistLibrarySnapshot {
        let sourceURL: URL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            sourceURL = fileURL
        } else if let fallbackFileURL,
                  FileManager.default.fileExists(atPath: fallbackFileURL.path) {
            sourceURL = fallbackFileURL
        } else {
            return .empty
        }

        let data = try Data(contentsOf: sourceURL)
        let envelope = try Self.makeDecoder().decode(PersistedPlaylistEnvelope.self, from: data)
        guard envelope.schemaVersion == Self.currentSchemaVersion else {
            throw PlaylistPersistenceError.unsupportedSchemaVersion(envelope.schemaVersion)
        }

        let snapshot = PlaylistLibrarySnapshot(
            playlists: envelope.playlists,
            activePlaylistID: envelope.activePlaylistID,
            rotationStates: envelope.rotationStates,
            macOSDefaultPlaylistSeedVersion: envelope.macOSDefaultPlaylistSeedVersion
        )
        try validate(snapshot)
        return snapshot
    }

    /// Distinguishes a genuinely new install from a user who intentionally
    /// deleted every playlist. An existing empty snapshot must never cause the
    /// introductory macOS playlists to reappear on the next launch.
    public var hasStoredSnapshot: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
            || fallbackFileURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
    }

    /// Validates first, then replaces the file atomically so a crash cannot
    /// leave behind a half-written playlist library.
    public func save(_ snapshot: PlaylistLibrarySnapshot) throws {
        try validate(snapshot)

        let envelope = PersistedPlaylistEnvelope(
            schemaVersion: Self.currentSchemaVersion,
            playlists: snapshot.playlists,
            activePlaylistID: snapshot.activePlaylistID,
            rotationStates: snapshot.rotationStates,
            macOSDefaultPlaylistSeedVersion: snapshot.macOSDefaultPlaylistSeedVersion
        )
        let data = try Self.makeEncoder().encode(envelope)

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }

    private func validate(_ snapshot: PlaylistLibrarySnapshot) throws {
        var playlistIDs = Set<UUID>()
        for playlist in snapshot.playlists {
            guard playlistIDs.insert(playlist.id).inserted else {
                throw PlaylistPersistenceError.invalidSnapshot(
                    "collection ID \(playlist.id.uuidString) appears more than once"
                )
            }
            guard !playlist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PlaylistPersistenceError.invalidSnapshot(
                    "collection \(playlist.id.uuidString) has an empty name"
                )
            }
            guard playlist.rotationInterval.isFinite, playlist.rotationInterval > 0 else {
                throw PlaylistPersistenceError.invalidSnapshot(
                    "collection \(playlist.id.uuidString) has an invalid rotation interval"
                )
            }

            var itemIDs = Set<UUID>()
            for item in playlist.items {
                guard itemIDs.insert(item.id).inserted else {
                    throw PlaylistPersistenceError.invalidSnapshot(
                        "collection \(playlist.id.uuidString) repeats item ID \(item.id.uuidString)"
                    )
                }
                guard !item.wallpaperID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw PlaylistPersistenceError.invalidSnapshot(
                        "collection item \(item.id.uuidString) has an empty wallpaper ID"
                    )
                }
            }

            var scheduleIDs = Set<UUID>()
            var occupiedMinutes = Set<Int>()
            for window in playlist.scheduleWindows {
                guard scheduleIDs.insert(window.id).inserted else {
                    throw PlaylistPersistenceError.invalidSnapshot(
                        "collection \(playlist.id.uuidString) repeats schedule window ID \(window.id.uuidString)"
                    )
                }
                guard window.rotationInterval.isFinite, window.rotationInterval > 0 else {
                    throw PlaylistPersistenceError.invalidSnapshot(
                        "collection \(playlist.id.uuidString) has an invalid scheduled rotation interval"
                    )
                }
                guard Set(window.itemIDs).count == window.itemIDs.count,
                      Set(window.itemIDs).isSubset(of: itemIDs) else {
                    throw PlaylistPersistenceError.invalidSnapshot(
                        "collection \(playlist.id.uuidString) has a schedule with invalid wallpaper references"
                    )
                }
                for minute in 0 ..< 1_440 where window.contains(minuteOfDay: minute) {
                    guard occupiedMinutes.insert(minute).inserted else {
                        throw PlaylistPersistenceError.invalidSnapshot(
                            "collection \(playlist.id.uuidString) has overlapping schedule windows"
                        )
                    }
                }
            }
        }

        if let activePlaylistID = snapshot.activePlaylistID,
           !playlistIDs.contains(activePlaylistID) {
            throw PlaylistPersistenceError.invalidSnapshot(
                "active collection \(activePlaylistID.uuidString) does not exist"
            )
        }

        var statePlaylistIDs = Set<UUID>()
        for state in snapshot.rotationStates {
            guard playlistIDs.contains(state.playlistID) else {
                throw PlaylistPersistenceError.invalidSnapshot(
                    "rotation state references missing collection \(state.playlistID.uuidString)"
                )
            }
            guard statePlaylistIDs.insert(state.playlistID).inserted else {
                throw PlaylistPersistenceError.invalidSnapshot(
                    "collection \(state.playlistID.uuidString) has more than one rotation state"
                )
            }
            guard state.selectedAt.timeIntervalSinceReferenceDate.isFinite else {
                throw PlaylistPersistenceError.invalidSnapshot(
                    "collection \(state.playlistID.uuidString) has an invalid selection date"
                )
            }
        }
        if let seedVersion = snapshot.macOSDefaultPlaylistSeedVersion,
           seedVersion <= 0 {
            throw PlaylistPersistenceError.invalidSnapshot(
                "the macOS default collection seed version is invalid"
            )
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}

private struct PersistedPlaylistEnvelope: Codable {
    let schemaVersion: Int
    let playlists: [WallpaperPlaylist]
    let activePlaylistID: UUID?
    let rotationStates: [PlaylistRotationState]
    let macOSDefaultPlaylistSeedVersion: Int?
}
