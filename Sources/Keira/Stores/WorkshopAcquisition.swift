import AppKit
import Observation

/// Keep acquisition independent of the inspector, which is replaced when a
/// previously uninstalled project first appears in the library.
@MainActor @Observable
final class WorkshopAcquisition {
    struct Request: Identifiable {
        let id = UUID()
        let item: SteamWorkshopItem
        let instant: Bool
        let subscribed: Bool
    }

    var transfer: Request?
    private(set) var waitingForSteam: String?
    @ObservationIgnored private var latest: Request?
    @ObservationIgnored private var instantID: UUID?
    @ObservationIgnored private var watcher: Task<Void, Never>?

    func begin(_ item: SteamWorkshopItem, instant: Bool, subscribed: Bool) -> Request {
        invalidate()
        let request = Request(item: item, instant: instant, subscribed: subscribed)
        latest = request
        instantID = instant ? request.id : nil
        return request
    }

    /// A newer playback decision cancels only automatic playback. A confirmed
    /// subscription should still be picked up even with periodic scans off.
    func cancelInstantApply() { instantID = nil }

    func invalidate(itemID: String? = nil) {
        guard itemID == nil || latest?.item.id == itemID else { return }
        latest = nil
        instantID = nil
        watcher?.cancel()
        watcher = nil
        waitingForSteam = nil
    }

    func download(_ item: SteamWorkshopItem, library: WallpaperStore) {
        guard transfer == nil, WorkshopDownload.supports(item) else { return }
        transfer = begin(item, instant: library.settings.appliesWallpaperOnSelection, subscribed: false)
    }

    func subscribed(_ request: Request, library: WallpaperStore, revision: Int) {
        guard latest?.id == request.id, request.subscribed else { return }
        let item = request.item
        if library.installedProject(for: item) != nil {
            complete(request, library: library)
            return
        }
        guard WorkshopDownload.supports(item) else { return }
        let roots = library.settings.customLibraryRoots
        let steamRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.valvesoftware.steam").isEmpty
        watcher = Task { [weak self, weak library] in
            let ready = await Task.detached(priority: .userInitiated) {
                steamRunning && LocalSteamInstallInspector().inspect().appIsInstalled
            }.value
            guard let self, !Task.isCancelled, self.latest?.id == request.id,
                  SteamWorkshopCredentials.shared.keyRevision == revision else { return }
            // Steam's own installation auto-updates. Avoid creating a second,
            // independently managed copy when the desktop client is ready.
            guard ready else {
                if self.transfer == nil && !SteamWorkshopCredentials.shared.downloadBusy {
                    self.transfer = request
                } else {
                    library?.presentNotice(UserNotice(message: "Subscribed. Choose Download when your current transfer finishes.", style: .info))
                }
                return
            }
            self.waitingForSteam = item.id
            defer { if self.latest?.id == request.id { self.waitingForSteam = nil } }
            let deadline = ContinuousClock.now.advanced(by: .seconds(180))
            while !Task.isCancelled, ContinuousClock.now < deadline {
                guard self.latest?.id == request.id, SteamWorkshopCredentials.shared.keyRevision == revision else { return }
                let complete = await Task.detached(priority: .utility) {
                    let directories = SteamLibraryLocator().discoverWorkshopContentDirectories(customRoots: roots)
                    return LibraryScanner().hasCompletedWorkshopItem(item.id, in: directories)
                }.value
                guard !Task.isCancelled, let library, self.latest?.id == request.id,
                      SteamWorkshopCredentials.shared.keyRevision == revision else { return }
                if complete {
                    await self.refreshAfterInstall(request, library: library, revision: revision)
                    return
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            if !Task.isCancelled, let library, self.latest?.id == request.id {
                library.presentNotice(UserNotice(message: "Still waiting for Steam. Check Steam Downloads or choose Download for a local copy.", style: .info))
            }
        }
    }

    func refreshAfterInstall(_ request: Request, library: WallpaperStore, revision: Int) async {
        // An in-flight scan may predate the new files.
        if library.isRefreshing { await library.refreshAndWait() }
        await library.refreshAndWait()
        guard !Task.isCancelled, SteamWorkshopCredentials.shared.keyRevision == revision else { return }
        complete(request, library: library)
    }

    func complete(_ request: Request, library: WallpaperStore) {
        guard latest?.id == request.id else { return }
        latest = nil
        waitingForSteam = nil
        let item = request.item
        guard WorkshopDownload.supports(item), let project = library.installedProject(for: item), !library.isHidden(project),
              item.isVisible(showsMatureContent: library.settings.showsMatureContent),
              project.kind == WallpaperKind(projectType: item.wallpaperType), project.canApply else {
            library.presentNotice(UserNotice(message: "This wallpaper is hidden or unavailable for playback. Check your Library.", style: .info))
            return
        }
        if instantID == request.id && library.settings.appliesWallpaperOnSelection {
            library.applySelectedProjectIfConfigured(project)
        } else {
            library.presentNotice(UserNotice(message: "Downloaded \(project.title).", style: .success))
        }
    }
}
