import Foundation

/// The order in which a playlist visits its wallpaper entries.
public enum PlaylistPlaybackOrder: String, Codable, CaseIterable, Sendable {
    case sequential
    case shuffled
}

/// A stable playlist entry. The entry ID is distinct from the wallpaper ID so
/// a future UI can safely reorder entries and, when useful, include a wallpaper
/// more than once.
public struct WallpaperPlaylistItem: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var wallpaperID: String

    public init(id: UUID = UUID(), wallpaperID: String) {
        self.id = id
        self.wallpaperID = wallpaperID
    }
}

enum PlaylistIcon: String, CaseIterable, Sendable {
    case stack = "rectangle.stack"
    case folder, photo, film, sparkles, heart, star, leaf, globe, airplane
    case games = "gamecontroller"
    case mountains = "mountain.2"
    case city = "building.2"
    case ocean = "water.waves"
    case music = "music.note"
    case day = "sun.max"
    case night = "moon.stars"
}

/// A renderer-independent playlist. It stores wallpaper IDs rather than file
/// URLs so library rescans and Steam content moves do not invalidate it.
public struct WallpaperPlaylist: Identifiable, Codable, Equatable, Sendable {
    public static let defaultRotationInterval: TimeInterval = 5 * 60

    public var id: UUID
    public var name: String
    var icon: PlaylistIcon = .stack
    public var items: [WallpaperPlaylistItem]
    public var playbackOrder: PlaylistPlaybackOrder
    public var rotationInterval: TimeInterval
    public var shuffleSeed: UInt64
    public var scheduleWindows: [PlaylistScheduleWindow]

    public init(
        id: UUID = UUID(),
        name: String,
        items: [WallpaperPlaylistItem] = [],
        playbackOrder: PlaylistPlaybackOrder = .sequential,
        rotationInterval: TimeInterval = WallpaperPlaylist.defaultRotationInterval,
        shuffleSeed: UInt64 = UInt64.random(in: .min ... .max),
        scheduleWindows: [PlaylistScheduleWindow] = []
    ) {
        self.id = id
        self.name = name
        self.items = items
        self.playbackOrder = playbackOrder
        self.rotationInterval = rotationInterval
        self.shuffleSeed = shuffleSeed
        self.scheduleWindows = scheduleWindows
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, items, playbackOrder, rotationInterval, shuffleSeed, scheduleWindows
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        if let symbol = try container.decodeIfPresent(String.self, forKey: .icon) {
            icon = PlaylistIcon(rawValue: symbol) ?? .stack
        }
        items = try container.decode([WallpaperPlaylistItem].self, forKey: .items)
        playbackOrder = try container.decode(PlaylistPlaybackOrder.self, forKey: .playbackOrder)
        rotationInterval = try container.decode(TimeInterval.self, forKey: .rotationInterval)
        shuffleSeed = try container.decode(UInt64.self, forKey: .shuffleSeed)
        scheduleWindows = try container.decodeIfPresent(
            [PlaylistScheduleWindow].self,
            forKey: .scheduleWindows
        ) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        if icon != .stack {
            try container.encode(icon.rawValue, forKey: .icon)
        }
        try container.encode(items, forKey: .items)
        try container.encode(playbackOrder, forKey: .playbackOrder)
        try container.encode(rotationInterval, forKey: .rotationInterval)
        try container.encode(shuffleSeed, forKey: .shuffleSeed)
        if !scheduleWindows.isEmpty {
            try container.encode(scheduleWindows, forKey: .scheduleWindows)
        }
    }
}

/// Minimal state needed to resume a playlist on exactly the same entry and
/// schedule after relaunching Keira.
public struct PlaylistRotationState: Codable, Equatable, Sendable {
    public var playlistID: UUID
    public var step: UInt64
    public var selectedAt: Date
    public var scheduleWindowID: UUID?

    public init(
        playlistID: UUID,
        step: UInt64 = 0,
        selectedAt: Date,
        scheduleWindowID: UUID? = nil
    ) {
        self.playlistID = playlistID
        self.step = step
        self.selectedAt = selectedAt
        self.scheduleWindowID = scheduleWindowID
    }
}

/// Everything the playlist layer needs to persist. The UI may select a
/// playlist without activating it, so only the active playback ID lives here.
public struct PlaylistLibrarySnapshot: Equatable, Sendable {
    /// User-defined source-list order. Persistence must retain this array
    /// order; names are intentionally not used as an implicit sort key.
    public var playlists: [WallpaperPlaylist]
    public var activePlaylistID: UUID?
    public var rotationStates: [PlaylistRotationState]
    public var macOSDefaultPlaylistSeedVersion: Int?

    public init(
        playlists: [WallpaperPlaylist] = [],
        activePlaylistID: UUID? = nil,
        rotationStates: [PlaylistRotationState] = [],
        macOSDefaultPlaylistSeedVersion: Int? = nil
    ) {
        self.playlists = playlists
        self.activePlaylistID = activePlaylistID
        self.rotationStates = rotationStates
        self.macOSDefaultPlaylistSeedVersion = macOSDefaultPlaylistSeedVersion
    }

    public static let empty = PlaylistLibrarySnapshot()

    public func rotationState(for playlistID: UUID) -> PlaylistRotationState? {
        rotationStates.first { $0.playlistID == playlistID }
    }
}

extension WallpaperPlaylist {
    func containsAllWallpapers(_ ids: [String]) -> Bool {
        let existing = Set(items.map(\.wallpaperID))
        return ids.allSatisfy(existing.contains)
    }

    enum EntryPosition { case first, last }

    mutating func moveEntry(_ id: UUID, to position: EntryPosition) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        let destination = position == .first ? 0 : items.count - 1
        guard index != destination else { return false }
        let item = items.remove(at: index)
        items.insert(item, at: destination)
        return true
    }
}
