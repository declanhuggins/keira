import Foundation

@MainActor
extension WallpaperStore {
    var displayProfiles: [DisplayProfile] {
        settings.displayProfiles.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func hasDisplayProfile(named rawName: String, excluding id: UUID? = nil) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return settings.displayProfiles.contains {
            $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    func displayAssignment(for displayIdentifier: String) -> DisplayContentAssignment? {
        settings.displayAssignments[displayIdentifier]
    }

    func displayAssignmentTitle(for displayIdentifier: String) -> String {
        guard let assignment = displayAssignment(for: displayIdentifier) else {
            return "Follow default wallpaper"
        }
        switch assignment {
        case .wallpaper(let projectID):
            return project(withID: projectID)?.title ?? "Unavailable wallpaper"
        case .playlist(let playlistID):
            return playlist(withID: playlistID).map { "Collection: \($0.name)" }
                ?? "Unavailable collection"
        }
    }

    func assignSelectedWallpaper(to displayIdentifier: String) {
        guard let project = selectedProject else {
            presentNotice(UserNotice(message: "Select a wallpaper in the Library first.", style: .warning))
            return
        }
        setDisplayAssignment(.wallpaper(projectID: project.id), for: displayIdentifier)
    }

    func assignPlaylist(_ playlistID: UUID, to displayIdentifier: String) {
        guard let playlist = playlist(withID: playlistID), !playlist.items.isEmpty else {
            presentNotice(UserNotice(message: "That collection has no available wallpapers.", style: .warning))
            return
        }
        setDisplayAssignment(.playlist(playlistID: playlistID), for: displayIdentifier)
    }

    func clearDisplayAssignment(for displayIdentifier: String) {
        setDisplayAssignment(nil, for: displayIdentifier)
    }

    @discardableResult
    func saveDisplayProfile(named rawName: String) -> UUID? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            presentNotice(UserNotice(message: "Give the display profile a name.", style: .warning))
            return nil
        }
        guard !hasDisplayProfile(named: name) else {
            presentNotice(UserNotice(message: "A display profile with that name already exists.", style: .warning))
            return nil
        }
        let defaultContent: DisplayContentAssignment? = if let activePlaylistID {
            .playlist(playlistID: activePlaylistID)
        } else if let appliedProjectID {
            .wallpaper(projectID: appliedProjectID)
        } else {
            nil
        }
        let profile = DisplayProfile(
            name: name,
            layoutMode: settings.displayMode,
            defaultContent: defaultContent,
            assignments: settings.displayAssignments
        )
        settings.displayProfiles.append(profile)
        return profile.id
    }

    @discardableResult
    func renameDisplayProfile(id: UUID, to rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              !hasDisplayProfile(named: name, excluding: id),
              let index = settings.displayProfiles.firstIndex(where: { $0.id == id })
        else { return false }
        settings.displayProfiles[index].name = name
        return true
    }

    func deleteDisplayProfile(id: UUID) {
        settings.displayProfiles.removeAll { $0.id == id }
    }

    @discardableResult
    func loadDisplayProfile(id: UUID) -> Bool {
        guard let profile = settings.displayProfiles.first(where: { $0.id == id }) else {
            presentNotice(UserNotice(message: "That display profile is no longer available.", style: .warning))
            return false
        }

        for display in ConnectedDisplayDescriptor.current {
            try? desktopController.removeDisplayWallpaper(for: display.id)
            sceneRuntime.removeDisplay(display.id)
        }
        settings.displayMode = profile.layoutMode
        settings.displayAssignments = profile.assignments
        applyContentAssignment(profile.defaultContent)
        reconcileDisplayAssignments()
        return true
    }

    func applyContentAssignment(_ assignment: DisplayContentAssignment?) {
        guard let assignment else { return }
        switch assignment {
        case .wallpaper(let projectID):
            guard let project = project(withID: projectID), project.canApply else {
                presentNotice(UserNotice(message: "The requested wallpaper is unavailable.", style: .warning))
                return
            }
            select(project: project)
            applyManually(project: project, remember: true)
        case .playlist(let playlistID):
            guard playlist(withID: playlistID) != nil else {
                presentNotice(UserNotice(message: "The requested collection is unavailable.", style: .warning))
                return
            }
            startPlaylist(playlistID)
        }
    }

    func applyApplicationRuleContent(_ action: ApplicationRuleContentAction?) {
        guard let action else { return }
        switch action {
        case .wallpaper(let projectID):
            applyContentAssignment(.wallpaper(projectID: projectID))
        case .playlist(let playlistID):
            applyContentAssignment(.playlist(playlistID: playlistID))
        case .displayProfile(let profileID):
            _ = loadDisplayProfile(id: profileID)
        }
    }

    func cancelDisplaySceneTasks() -> [String: String] {
        let scenes = displaySceneIDs
        displaySceneIDs.removeAll()
        for identifier in scenes.keys {
            displayApplyTasks.removeValue(forKey: identifier)?.cancel()
        }
        return scenes
    }

    func restartDisplayScenes(_ scenes: [String: String]) {
        // Preserve the collection's current item and its existing rotation timer.
        for (identifier, id) in scenes {
            guard let project = project(withID: id), project.kind == .scene else { continue }
            apply(project, toDisplay: identifier)
        }
    }

    func cancelDisplayTasks() {
        displaySceneIDs.removeAll()
        for task in displayApplyTasks.values { task.cancel() }
        displayApplyTasks.removeAll()
        for task in displayPlaylistRotationTasks.values { task.cancel() }
        displayPlaylistRotationTasks.removeAll()
    }

    func reconcileDisplayAssignments() {
        cancelDisplayTasks()

        let connected = Set(ConnectedDisplayDescriptor.current.map(\.id))
        sceneRuntime.reconcileDisplays(connectedIdentifiers: connected)
        for (identifier, assignment) in settings.displayAssignments where connected.contains(identifier) {
            switch assignment {
            case .wallpaper(let projectID):
                guard let project = project(withID: projectID) else { continue }
                apply(project, toDisplay: identifier)
            case .playlist(let playlistID):
                startDisplayPlaylist(playlistID, on: identifier)
            }
        }
    }

    private func setDisplayAssignment(
        _ assignment: DisplayContentAssignment?,
        for displayIdentifier: String
    ) {
        displaySceneIDs.removeValue(forKey: displayIdentifier)
        displayPlaylistRotationTasks[displayIdentifier]?.cancel()
        displayPlaylistRotationTasks.removeValue(forKey: displayIdentifier)
        displayApplyTasks[displayIdentifier]?.cancel()
        displayApplyTasks.removeValue(forKey: displayIdentifier)
        guard let assignment else {
            settings.displayAssignments.removeValue(forKey: displayIdentifier)
            sceneRuntime.removeDisplay(displayIdentifier)
            do {
                try desktopController.removeDisplayWallpaper(for: displayIdentifier)
            } catch {
                presentNotice(UserNotice(message: error.localizedDescription, style: .error))
            }
            return
        }
        settings.displayAssignments[displayIdentifier] = assignment

        switch assignment {
        case .wallpaper(let projectID):
            if let project = project(withID: projectID) { apply(project, toDisplay: displayIdentifier) }
        case .playlist(let playlistID):
            startDisplayPlaylist(playlistID, on: displayIdentifier)
        }
    }

    private func startDisplayPlaylist(_ playlistID: UUID, on displayIdentifier: String) {
        guard let playlist = playlist(withID: playlistID), !playlist.items.isEmpty else { return }
        displayPlaylistRotationTasks[displayIdentifier] = Task { @MainActor [weak self] in
            guard let self,
                  var selection = self.playlistRotationEngine.start(playlist, at: Date()) else {
                return
            }
            while !Task.isCancelled {
                if let project = self.project(withID: selection.item.wallpaperID),
                   project.canApply {
                    self.apply(project, toDisplay: displayIdentifier)
                }

                let delay = max(0, selection.nextRotationDate.timeIntervalSinceNow)
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch { return }
                guard !Task.isCancelled else { return }
                let now = Date()
                guard let next = self.playlistRotationEngine.advanceIfDue(
                    playlist,
                    state: selection.state,
                    at: now
                ) ?? self.playlistRotationEngine.advance(
                    playlist,
                    state: selection.state,
                    at: now
                ) else { return }
                selection = next
            }
        }
    }

    private func apply(_ project: WallpaperProject, toDisplay displayIdentifier: String) {
        refreshPowerBeforePlayback()
        displaySceneIDs.removeValue(forKey: displayIdentifier)
        displayApplyTasks.removeValue(forKey: displayIdentifier)?.cancel()
        if project.kind == .image, let url = project.entryURL, AppleDesktopPictureSourcePolicy.allows(url) {
            guard cacheNetworkPreferences.appleMediaNetworkMode.allowsDownloads else {
                presentNotice(UserNotice(message: "Apple media downloads are disabled in Cache & Network settings.", style: .warning))
                return
            }
            let cache = appleDesktopPictureMediaCache
            displayApplyTasks[displayIdentifier] = Task { [weak self] in
                do {
                    let local = try await cache.localImageURL(for: url, projectID: project.id)
                    try Task.checkCancellation()
                    self?.applyLocalProject(Self.replacingEntryURL(in: project, with: local), toDisplay: displayIdentifier)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.presentNotice(UserNotice(message: error.localizedDescription, style: .error))
                }
            }
            return
        }
        if project.kind == .scene {
            guard settings.enablesExperimentalSceneRuntime else { return }
            displaySceneIDs[displayIdentifier] = project.id
            displayApplyTasks[displayIdentifier] = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, self.settings.enablesExperimentalSceneRuntime else { return }
                do {
                    try self.desktopController.removeDisplayWallpaper(for: displayIdentifier)
                    try await self.sceneRuntime.apply(
                        project: project,
                        runtimePath: self.settings.sceneRuntimeApplicationPath,
                        assetsPath: self.settings.sceneAssetsDirectoryPath,
                        customLibraryRoots: self.settings.customLibraryRoots,
                        frameRate: self.settings.frameRate.framesPerSecond,
                        quality: self.settings.quality,
                        sceneQualityOptions: self.settings.sceneQualityOptions,
                        renderResolutionScale: self.settings.renderResolutionScale,
                        scaling: self.presentation(for: project).scaling,
                        muted: self.presentation(for: project).muteOverride ?? self.settings.muteAudio,
                        allowsInteraction: self.settings.allowsInteraction,
                        allowsAudioResponse: self.settings.allowsSceneAudioResponse,
                        allowsSceneScripts: self.settings.allowsSceneScripts,
                        userProperties: self.propertyValues[project.id] ?? [:],
                        targetDisplayIdentifiers: [displayIdentifier],
                        presentation: self.presentation(for: project),
                        spansDisplays: false
                    )
                    try Task.checkCancellation()
                    self.startMonitoringPlayback()
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self.presentNotice(UserNotice(
                        message: "Could not apply \(project.title) to that display: \(error.localizedDescription)",
                        style: .error
                    ))
                }
            }
            return
        }
        applyLocalProject(project, toDisplay: displayIdentifier)
    }

    private func applyLocalProject(_ project: WallpaperProject, toDisplay displayIdentifier: String) {
        sceneRuntime.removeDisplay(displayIdentifier)
        do {
            try desktopController.apply(
                project: project,
                scaling: presentation(for: project).scaling,
                frameRate: settings.frameRate.framesPerSecond,
                muted: presentation(for: project).audioMuted(defaultMuted: settings.muteAudio),
                renderResolutionScale: settings.renderResolutionScale,
                toDisplay: displayIdentifier,
                allowsInteraction: settings.allowsInteraction,
                userProperties: propertyValues[project.id] ?? [:],
                presentation: presentation(for: project),
                allowsAudioResponse: settings.allowsWebAudioResponse,
                allowsMediaIntegration: settings.allowsWebMediaIntegration
            )
            startMonitoringPlayback()
        } catch {
            presentNotice(UserNotice(
                message: "Could not apply \(project.title) to that display: \(error.localizedDescription)",
                style: .error
            ))
        }
    }
}
