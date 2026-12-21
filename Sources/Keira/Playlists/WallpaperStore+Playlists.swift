import Foundation
import SwiftUI

@MainActor
extension WallpaperStore {
    var playlists: [WallpaperPlaylist] {
        playlistSnapshot.playlists
    }

    var activePlaylistID: UUID? {
        playlistSnapshot.activePlaylistID
    }

    var activePlaylist: WallpaperPlaylist? {
        guard let activePlaylistID else { return nil }
        return playlistSnapshot.playlists.first { $0.id == activePlaylistID }
    }

    func seedDefaultMacOSPlaylistsIfNeeded(from projects: [WallpaperProject]) {
        guard playlistsAreEditable else { return }

        if let seedVersion = playlistSnapshot.macOSDefaultPlaylistSeedVersion {
            guard seedVersion < MacOSDefaultPlaylistFactory.currentSeedVersion else { return }
            var updated = playlistSnapshot
            updated.playlists = MacOSDefaultPlaylistFactory.migrateLegacyNames(
                in: updated.playlists
            )
            updated.macOSDefaultPlaylistSeedVersion = MacOSDefaultPlaylistFactory.currentSeedVersion
            _ = persistPlaylistSnapshot(updated)
            return
        }

        let playlists = MacOSDefaultPlaylistFactory.makePlaylists(projects: projects)
        guard !playlists.isEmpty else { return }
        var updated = playlistSnapshot
        let existingNames = Set(updated.playlists.map { $0.name.lowercased() })
        updated.playlists.append(contentsOf: playlists.filter {
            !existingNames.contains($0.name.lowercased())
        })
        updated.macOSDefaultPlaylistSeedVersion = MacOSDefaultPlaylistFactory.currentSeedVersion
        _ = persistPlaylistSnapshot(updated)
    }

    func playlist(withID playlistID: UUID) -> WallpaperPlaylist? {
        playlistSnapshot.playlists.first { $0.id == playlistID }
    }

    @discardableResult
    func savePlaylist(_ playlist: WallpaperPlaylist) -> Bool {
        guard playlistsAreEditable else {
            presentNotice(
                UserNotice(
                    message: playlistMessage ?? "This collection library cannot be edited.",
                    style: .error
                )
            )
            return false
        }
        let trimmedName = playlist.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            presentNotice(UserNotice(message: "Give the collection a name.", style: .warning))
            return false
        }
        guard playlist.rotationInterval.isFinite, playlist.rotationInterval > 0 else {
            presentNotice(UserNotice(message: "Choose a rotation interval greater than zero.", style: .warning))
            return false
        }

        var normalizedPlaylist = playlist
        normalizedPlaylist.name = trimmedName
        var updated = playlistSnapshot
        let wasActive = updated.activePlaylistID == playlist.id
        if let index = updated.playlists.firstIndex(where: { $0.id == playlist.id }) {
            // Cosmetic edits must leave the running rotation and its cursor intact.
            updated.playlists[index].name = trimmedName
            updated.playlists[index].icon = playlist.icon
            if updated.playlists[index] == normalizedPlaylist {
                return persistPlaylistSnapshot(updated)
            }
            updated.playlists[index] = normalizedPlaylist
        } else {
            updated.playlists.append(normalizedPlaylist)
        }
        if wasActive {
            updated.activePlaylistID = nil
            updated.rotationStates.removeAll { $0.playlistID == playlist.id }
        }

        guard persistPlaylistSnapshot(updated) else { return false }
        if wasActive, !normalizedPlaylist.items.isEmpty {
            startPlaylist(normalizedPlaylist.id)
        }
        return true
    }

    @discardableResult
    func createPlaylist(
        name: String,
        projectIDs: [String],
        playbackOrder: PlaylistPlaybackOrder = .sequential,
        rotationInterval: TimeInterval = WallpaperPlaylist.defaultRotationInterval
    ) -> UUID? {
        let playlist = WallpaperPlaylist(
            name: name,
            items: uniqueProjectIDs(projectIDs).map {
                WallpaperPlaylistItem(wallpaperID: $0)
            },
            playbackOrder: playbackOrder,
            rotationInterval: rotationInterval
        )
        return savePlaylist(playlist) ? playlist.id : nil
    }

    /// List supplies an insertion boundary in the original, pre-move array.
    func movePlaylists(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard playlistsAreEditable, !offsets.isEmpty,
              offsets.allSatisfy(playlists.indices.contains),
              (0...playlists.count).contains(destination) else { return }
        var updated = playlistSnapshot
        updated.playlists.move(fromOffsets: offsets, toOffset: destination)
        guard updated.playlists.map(\.id) != playlists.map(\.id) else { return }
        _ = persistPlaylistSnapshot(updated)
    }

    func deletePlaylist(_ playlistID: UUID) {
        guard playlistSnapshot.playlists.contains(where: { $0.id == playlistID }) else { return }
        var updated = playlistSnapshot
        updated.playlists.removeAll { $0.id == playlistID }
        updated.rotationStates.removeAll { $0.playlistID == playlistID }
        let deletesActivePlaylist = updated.activePlaylistID == playlistID
        if deletesActivePlaylist {
            updated.activePlaylistID = nil
        }
        guard persistPlaylistSnapshot(updated) else { return }
        if deletesActivePlaylist {
            playlistRotationTask?.cancel()
            playlistRotationTask = nil
        }
        presentNotice(UserNotice(message: "Collection deleted.", style: .info))
    }

    func movePlaylistEntry(
        _ entryID: UUID, in playlistID: UUID, to position: WallpaperPlaylist.EntryPosition
    ) -> Bool {
        var updated = playlistSnapshot
        guard let index = updated.playlists.firstIndex(where: { $0.id == playlistID }),
              updated.playlists[index].moveEntry(entryID, to: position) else { return false }
        if let cursor = updated.rotationStates.firstIndex(where: { $0.playlistID == playlistID }),
           let playing = playlistRotationEngine.current(playlists[index], state: updated.rotationStates[cursor]) {
            updated.rotationStates[cursor] = playlistRotationEngine.cursorAfterReordering(
                updated.playlists[index], state: playing.state, currentItemID: playing.item.id
            )
        }
        return persistPlaylistSnapshot(updated)
    }

    func removeProjectIDs(_ projectIDs: [String], from playlistID: UUID) {
        guard var playlist = playlist(withID: playlistID) else { return }
        let ids = Set(projectIDs)
        let removed = Set(playlist.items.filter { ids.contains($0.wallpaperID) }.map(\.id))
        guard !removed.isEmpty else { return }
        playlist.items.removeAll { removed.contains($0.id) }
        for index in playlist.scheduleWindows.indices {
            playlist.scheduleWindows[index].itemIDs.removeAll { removed.contains($0) }
        }
        savePlaylist(playlist)
    }

    func addProjectIDs(_ projectIDs: [String], to playlistID: UUID) {
        guard var playlist = playlist(withID: playlistID) else { return }
        let existingIDs = Set(playlist.items.map(\.wallpaperID))
        let additions = uniqueProjectIDs(projectIDs)
            .filter { !existingIDs.contains($0) }
            .map { WallpaperPlaylistItem(wallpaperID: $0) }
        guard !additions.isEmpty else {
            presentNotice(UserNotice(message: "Those wallpapers are already in the collection.", style: .info))
            return
        }
        playlist.items.append(contentsOf: additions)
        guard savePlaylist(playlist) else { return }
        presentNotice(
            UserNotice(
                message: "Added \(additions.count) wallpaper\(additions.count == 1 ? "" : "s") to \(playlist.name).",
                style: .success
            )
        )
    }

    func menuWallpapers(in collection: WallpaperPlaylist?) -> [WallpaperProject] {
        let ids = collection.map { Set($0.items.map(\.wallpaperID)) }
        let available = projects.filter { project in
            (ids?.contains(project.id) ?? isFavorite(project))
                && project.canApply && !isHidden(project) && isContentVisible(project)
        }
        return libraryQuery.sortedForDisplay(available,
            translatedTitles: titleIndex.isIndexing ? [:] : titleIndex.translations,
            metadataByProjectID: projectMetadataByID)
    }

    var activeRotationName: String? {
        rotatingFavoriteID == nil ? activePlaylist?.name : "Favorites"
    }

    // Favorites follow the live library order without creating a saved collection.
    static func nextFavorite(after id: String?, in choices: [WallpaperProject]) -> WallpaperProject? {
        guard let id, let index = choices.firstIndex(where: { $0.id == id }) else { return choices.first }
        return choices[(index + 1) % choices.count]
    }

    func startFavoritesRotation() {
        guard let first = menuWallpapers(in: nil).first else { return }
        deactivatePlaylistForManualApply()
        playFavorite(first, at: Date())
    }

    private func playFavorite(_ project: WallpaperProject, at date: Date) {
        rotatingFavoriteID = project.id
        applyRotationProject(project)
        scheduleRotation(at: date.addingTimeInterval(WallpaperPlaylist.defaultRotationInterval))
    }

    func startPlaylist(_ playlistID: UUID, at date: Date = Date()) {
        guard let playlist = playlist(withID: playlistID), !playlist.items.isEmpty else {
            presentNotice(UserNotice(message: "Add at least one wallpaper before starting this collection.", style: .warning))
            return
        }
        guard let firstSelection = playlistRotationEngine.start(playlist, at: date),
              let playable = resolvePlayableSelection(firstSelection, in: playlist, at: date) else {
            presentNotice(UserNotice(message: "None of this collection's wallpapers are currently available.", style: .warning))
            return
        }
        activatePlaylistSelection(playable.selection, project: playable.project, playlist: playlist)
    }

    func stopPlaylist(showNotice: Bool = true) {
        guard activeRotationName != nil else { return }
        deactivatePlaylistForManualApply()
        if showNotice {
            presentNotice(UserNotice(message: "Collection rotation stopped.", style: .info))
        }
    }

    func advanceActivePlaylist(at date: Date = Date()) {
        if let rotatingFavoriteID {
            guard let next = Self.nextFavorite(after: rotatingFavoriteID, in: menuWallpapers(in: nil)) else {
                stopPlaylist(showNotice: false)
                return
            }
            playFavorite(next, at: date)
            return
        }
        guard let playlist = activePlaylist else { return }
        let selection: PlaylistRotationSelection?
        if let state = playlistSnapshot.rotationState(for: playlist.id) {
            selection = playlistRotationEngine.advanceIfDue(playlist, state: state, at: date)
                ?? playlistRotationEngine.advance(playlist, state: state, at: date)
        } else {
            selection = playlistRotationEngine.start(playlist, at: date)
        }
        guard let selection,
              let playable = resolvePlayableSelection(selection, in: playlist, at: date) else {
            presentNotice(UserNotice(message: "No available wallpaper remains in \(playlist.name).", style: .warning))
            return
        }
        activatePlaylistSelection(playable.selection, project: playable.project, playlist: playlist)
    }

    func resumeActivePlaylistIfNeeded(at date: Date = Date()) {
        guard let playlist = activePlaylist else { return }
        let selection: PlaylistRotationSelection?
        let isDue: Bool
        if let state = playlistSnapshot.rotationState(for: playlist.id) {
            if let advanced = playlistRotationEngine.advanceIfDue(playlist, state: state, at: date) {
                selection = advanced
                isDue = true
            } else {
                selection = playlistRotationEngine.current(playlist, state: state)
                isDue = false
            }
        } else {
            selection = playlistRotationEngine.start(playlist, at: date)
            isDue = true
        }
        guard let selection,
              let playable = resolvePlayableSelection(selection, in: playlist, at: date) else {
            scheduleActivePlaylistRotation()
            return
        }
        if !isDue,
           playable.selection.state == selection.state,
           appliedProjectID == playable.project.id {
            scheduleActivePlaylistRotation()
            return
        }
        activatePlaylistSelection(playable.selection, project: playable.project, playlist: playlist)
    }

    func deactivatePlaylistForManualApply() {
        playlistRotationTask?.cancel()
        playlistRotationTask = nil
        rotatingFavoriteID = nil
        guard playlistSnapshot.activePlaylistID != nil else { return }
        var updated = playlistSnapshot
        let activeID = updated.activePlaylistID
        updated.activePlaylistID = nil
        if let activeID {
            updated.rotationStates.removeAll { $0.playlistID == activeID }
        }
        do {
            try playlistPersistence.save(updated)
            replacePlaylistSnapshot(updated)
        } catch {
            // Rotation must still stop in this process; otherwise a manual
            // wallpaper choice could be unexpectedly replaced moments later.
            replacePlaylistSnapshot(updated)
            presentNotice(UserNotice(message: "Collection state could not be saved: \(error.localizedDescription)", style: .error))
        }
    }

    private func activatePlaylistSelection(
        _ selection: PlaylistRotationSelection,
        project: WallpaperProject,
        playlist: WallpaperPlaylist
    ) {
        var updated = playlistSnapshot
        updated.activePlaylistID = playlist.id
        updated.rotationStates.removeAll { $0.playlistID == playlist.id }
        updated.rotationStates.append(selection.state)
        guard persistPlaylistSnapshot(updated) else { return }

        rotatingFavoriteID = nil
        applyRotationProject(project)
        scheduleActivePlaylistRotation()
    }

    private func applyRotationProject(_ project: WallpaperProject) {
        isApplyingPlaylistSelection = true
        selectFromPlaylist(project: project)
        if !settings.appliesWallpaperOnSelection {
            apply(project: project, remember: true)
        }
        isApplyingPlaylistSelection = false
    }

    private func scheduleActivePlaylistRotation() {
        playlistRotationTask?.cancel()
        playlistRotationTask = nil
        guard let playlist = activePlaylist,
              let state = playlistSnapshot.rotationState(for: playlist.id),
              let current = playlistRotationEngine.current(playlist, state: state) else { return }

        if let next = playlistRotationEngine.advance(playlist, state: state, at: current.nextRotationDate),
           let project = project(withID: next.item.wallpaperID) {
            scheduleScenePreparation(project)
        }
        scheduleRotation(at: current.nextRotationDate)
    }

    private func scheduleRotation(at date: Date) {
        playlistRotationTask?.cancel()
        let delay = max(0, date.timeIntervalSinceNow)
        playlistRotationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.advanceActivePlaylist()
        }
    }

    private func resolvePlayableSelection(
        _ initialSelection: PlaylistRotationSelection,
        in playlist: WallpaperPlaylist,
        at date: Date
    ) -> (selection: PlaylistRotationSelection, project: WallpaperProject)? {
        var selection = initialSelection
        for _ in 0 ..< playlist.items.count {
            if let project = project(withID: selection.item.wallpaperID), project.canApply {
                return (selection, project)
            }
            guard let advanced = playlistRotationEngine.advance(
                playlist,
                state: selection.state,
                at: date
            ) else { return nil }
            selection = advanced
        }
        return nil
    }

    private func persistPlaylistSnapshot(_ updated: PlaylistLibrarySnapshot) -> Bool {
        guard playlistsAreEditable else {
            presentNotice(
                UserNotice(
                    message: playlistMessage ?? "This collection library cannot be edited.",
                    style: .error
                )
            )
            return false
        }
        do {
            try playlistPersistence.save(updated)
            replacePlaylistSnapshot(updated)
            return true
        } catch {
            presentNotice(UserNotice(message: "The collection could not be saved: \(error.localizedDescription)", style: .error))
            return false
        }
    }

    private func uniqueProjectIDs(_ projectIDs: [String]) -> [String] {
        var seen = Set<String>()
        return projectIDs.filter { projectID in
            !projectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && seen.insert(projectID).inserted
        }
    }
}
