import Foundation

/// A concrete wallpaper choice and the state that must be persisted after it
/// is applied.
public struct PlaylistRotationSelection: Equatable, Sendable {
    public let item: WallpaperPlaylistItem
    public let state: PlaylistRotationState
    public let nextRotationDate: Date

    public init(
        item: WallpaperPlaylistItem,
        state: PlaylistRotationState,
        nextRotationDate: Date
    ) {
        self.item = item
        self.state = state
        self.nextRotationDate = nextRotationDate
    }
}

/// Pure playlist scheduling logic. All choices are derived from the playlist,
/// persisted cursor, and supplied date; no process-random hash values or wall
/// clock reads are involved.
public struct PlaylistRotationEngine: Sendable {
    private let calendar: Calendar

    public init(calendar: Calendar = .autoupdatingCurrent) {
        self.calendar = calendar
    }

    /// Starts a playlist at its first deterministic entry.
    public func start(
        _ playlist: WallpaperPlaylist,
        at date: Date
    ) -> PlaylistRotationSelection? {
        makeSelection(
            playlist: playlist,
            state: PlaylistRotationState(playlistID: playlist.id, selectedAt: date),
            at: date
        )
    }

    /// Resolves a persisted cursor without changing it. A cursor belonging to
    /// another playlist is rejected rather than silently applying the wrong
    /// wallpaper.
    public func current(
        _ playlist: WallpaperPlaylist,
        state: PlaylistRotationState,
        at date: Date? = nil
    ) -> PlaylistRotationSelection? {
        guard state.playlistID == playlist.id else { return nil }
        return makeSelection(playlist: playlist, state: state, at: date ?? state.selectedAt)
    }

    /// Advances exactly once, as for a user pressing a Next button. The new
    /// interval begins at the supplied date.
    public func advance(
        _ playlist: WallpaperPlaylist,
        state: PlaylistRotationState,
        at date: Date
    ) -> PlaylistRotationSelection? {
        guard state.playlistID == playlist.id else {
            return start(playlist, at: date)
        }

        let schedule = PlaylistScheduleResolver.resolve(
            playlist: playlist,
            at: date,
            calendar: calendar
        )
        let changedWindow = state.scheduleWindowID != schedule.window?.id
        return makeSelection(
            playlist: playlist,
            state: PlaylistRotationState(
                playlistID: playlist.id,
                step: changedWindow ? 0 : state.step &+ 1,
                selectedAt: date,
                scheduleWindowID: schedule.window?.id
            ),
            at: date
        )
    }

    /// Advances only when the persisted schedule is due. If multiple intervals
    /// elapsed while the Mac slept, this catches up in one operation while
    /// keeping the original schedule anchored.
    public func advanceIfDue(
        _ playlist: WallpaperPlaylist,
        state: PlaylistRotationState,
        at date: Date
    ) -> PlaylistRotationSelection? {
        guard state.playlistID == playlist.id else {
            return start(playlist, at: date)
        }
        let schedule = PlaylistScheduleResolver.resolve(
            playlist: playlist,
            at: date,
            calendar: calendar
        )
        guard isValidInterval(schedule.rotationInterval) else { return nil }

        if state.scheduleWindowID != schedule.window?.id {
            return makeSelection(
                playlist: playlist,
                state: PlaylistRotationState(
                    playlistID: playlist.id,
                    selectedAt: date,
                    scheduleWindowID: schedule.window?.id
                ),
                at: date
            )
        }

        let elapsed = date.timeIntervalSince(state.selectedAt)
        guard elapsed >= schedule.rotationInterval else { return nil }

        let rawIntervals = max(1, floor(elapsed / schedule.rotationInterval))
        let intervals: UInt64
        if rawIntervals >= Double(UInt64.max) {
            intervals = .max
        } else {
            intervals = UInt64(rawIntervals)
        }
        let anchoredDate = state.selectedAt.addingTimeInterval(
            Double(intervals) * schedule.rotationInterval
        )

        return makeSelection(
            playlist: playlist,
            state: PlaylistRotationState(
                playlistID: playlist.id,
                step: state.step &+ intervals,
                selectedAt: anchoredDate,
                scheduleWindowID: schedule.window?.id
            ),
            at: date
        )
    }

    private func makeSelection(
        playlist: WallpaperPlaylist,
        state: PlaylistRotationState,
        at date: Date
    ) -> PlaylistRotationSelection? {
        let schedule = PlaylistScheduleResolver.resolve(
            playlist: playlist,
            at: date,
            calendar: calendar
        )
        guard isValidInterval(schedule.rotationInterval), !schedule.items.isEmpty else {
            return nil
        }

        var normalizedState = state
        normalizedState.scheduleWindowID = schedule.window?.id

        let item: WallpaperPlaylistItem
        switch playlist.playbackOrder {
        case .sequential:
            item = schedule.items[Int(normalizedState.step % UInt64(schedule.items.count))]
        case .shuffled:
            item = shuffledCycle(
                items: schedule.items,
                seed: playlist.shuffleSeed ^ scheduleSeed(schedule.window?.id),
                step: normalizedState.step
            )[Int(normalizedState.step % UInt64(schedule.items.count))]
        }

        let intervalDate = normalizedState.selectedAt.addingTimeInterval(schedule.rotationInterval)
        let nextDate = schedule.nextBoundary.map { min(intervalDate, $0) } ?? intervalDate

        return PlaylistRotationSelection(
            item: item,
            state: normalizedState,
            nextRotationDate: nextDate
        )
    }

    /// Keep the playing entry and its timer when only the order changes.
    func cursorAfterReordering(
        _ playlist: WallpaperPlaylist, state: PlaylistRotationState, currentItemID: UUID
    ) -> PlaylistRotationState {
        let schedule = PlaylistScheduleResolver.resolve(
            playlist: playlist, at: state.selectedAt, calendar: calendar
        )
        let order = playlist.playbackOrder == .sequential ? schedule.items : shuffledCycle(
            items: schedule.items,
            seed: playlist.shuffleSeed ^ scheduleSeed(schedule.window?.id),
            step: state.step
        )
        guard let index = order.firstIndex(where: { $0.id == currentItemID }) else { return state }
        var updated = state
        let cycleStart = state.step - state.step % UInt64(order.count)
        updated.step = cycleStart &+ UInt64(index)
        return updated
    }

    private func shuffledCycle(
        items: [WallpaperPlaylistItem],
        seed: UInt64,
        step: UInt64
    ) -> [WallpaperPlaylistItem] {
        let count = items.count
        guard count > 1 else { return items }

        let cycle = step / UInt64(count)
        let order: [WallpaperPlaylistItem]

        if count == 2 {
            // Reusing one seeded order for two entries avoids repeating the
            // last entry of one bag as the first entry of the next.
            order = shuffledOrder(items: items, seed: seed)
        } else {
            var candidate = shuffledOrder(
                items: items,
                seed: cycleSeed(base: seed, cycle: cycle)
            )

            if cycle > 0 {
                let previous = shuffledOrder(
                    items: items,
                    seed: cycleSeed(base: seed, cycle: cycle - 1)
                )
                if candidate[0].id == previous[count - 1].id {
                    // Swapping with a non-final position preserves the previous
                    // bag's raw final entry as the boundary reference.
                    candidate.swapAt(0, 1)
                }
            }
            order = candidate
        }

        return order
    }

    private func shuffledOrder(
        items: [WallpaperPlaylistItem],
        seed: UInt64
    ) -> [WallpaperPlaylistItem] {
        var result = items
        var generator = SplitMix64(state: seed)

        guard result.count > 1 else { return result }
        for index in stride(from: result.count - 1, through: 1, by: -1) {
            let destination = Int(generator.next() % UInt64(index + 1))
            result.swapAt(index, destination)
        }
        return result
    }

    private func cycleSeed(base: UInt64, cycle: UInt64) -> UInt64 {
        base ^ (cycle &* 0x9E37_79B9_7F4A_7C15)
    }

    private func scheduleSeed(_ id: UUID?) -> UInt64 {
        guard let id else { return 0 }
        var bytes = id.uuid
        return withUnsafeBytes(of: &bytes) { raw in
            raw.prefix(8).enumerated().reduce(UInt64(0)) { partial, pair in
                partial | (UInt64(pair.element) << UInt64(pair.offset * 8))
            }
        }
    }

    private func isValidInterval(_ interval: TimeInterval) -> Bool {
        interval.isFinite && interval > 0
    }
}

private struct SplitMix64 {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
