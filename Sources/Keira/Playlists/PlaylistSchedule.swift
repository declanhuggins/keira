import Foundation

/// A precise wall-clock window inside a playlist. Windows may cross midnight;
/// a start and end at the same minute represent a full day. An empty item list
/// means every item in the playlist participates in the window.
public struct PlaylistScheduleWindow: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var startMinuteOfDay: Int
    public var endMinuteOfDay: Int
    public var rotationInterval: TimeInterval
    public var itemIDs: [UUID]

    public init(
        id: UUID = UUID(),
        startMinuteOfDay: Int,
        endMinuteOfDay: Int,
        rotationInterval: TimeInterval,
        itemIDs: [UUID] = []
    ) {
        self.id = id
        self.startMinuteOfDay = Self.normalizedMinute(startMinuteOfDay)
        self.endMinuteOfDay = Self.normalizedMinute(endMinuteOfDay)
        self.rotationInterval = rotationInterval
        self.itemIDs = itemIDs
    }

    public func contains(minuteOfDay: Int) -> Bool {
        let minute = Self.normalizedMinute(minuteOfDay)
        if startMinuteOfDay == endMinuteOfDay { return true }
        if startMinuteOfDay < endMinuteOfDay {
            return minute >= startMinuteOfDay && minute < endMinuteOfDay
        }
        return minute >= startMinuteOfDay || minute < endMinuteOfDay
    }

    public func eligibleItems(in playlist: WallpaperPlaylist) -> [WallpaperPlaylistItem] {
        guard !itemIDs.isEmpty else { return playlist.items }
        let allowed = Set(itemIDs)
        return playlist.items.filter { allowed.contains($0.id) }
    }

    static func minuteOfDay(for date: Date, calendar: Calendar) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    static func normalizedMinute(_ minute: Int) -> Int {
        ((minute % 1_440) + 1_440) % 1_440
    }
}

struct PlaylistScheduleResolution: Equatable, Sendable {
    let window: PlaylistScheduleWindow?
    let items: [WallpaperPlaylistItem]
    let rotationInterval: TimeInterval
    let nextBoundary: Date?
}

enum PlaylistScheduleResolver {
    static func resolve(
        playlist: WallpaperPlaylist,
        at date: Date,
        calendar: Calendar
    ) -> PlaylistScheduleResolution {
        let minute = PlaylistScheduleWindow.minuteOfDay(for: date, calendar: calendar)
        let window = playlist.scheduleWindows.first { $0.contains(minuteOfDay: minute) }
        let items = window?.eligibleItems(in: playlist) ?? playlist.items
        return PlaylistScheduleResolution(
            window: window,
            items: items,
            rotationInterval: window?.rotationInterval ?? playlist.rotationInterval,
            nextBoundary: nextBoundary(after: date, windows: playlist.scheduleWindows, calendar: calendar)
        )
    }

    private static func nextBoundary(
        after date: Date,
        windows: [PlaylistScheduleWindow],
        calendar: Calendar
    ) -> Date? {
        guard !windows.isEmpty else { return nil }
        let startOfDay = calendar.startOfDay(for: date)
        var candidates: [Date] = []
        for dayOffset in 0 ... 2 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: startOfDay) else {
                continue
            }
            for window in windows {
                for minute in [window.startMinuteOfDay, window.endMinuteOfDay] {
                    guard let candidate = calendar.date(
                        byAdding: .minute,
                        value: minute,
                        to: day
                    ), candidate > date else { continue }
                    candidates.append(candidate)
                }
            }
        }
        return candidates.min()
    }
}
