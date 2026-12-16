import Foundation
import Observation

struct RemoteWallpaper: Identifiable, Sendable {
    let manifestItem: CompanionManifestItem
    let isDownloaded: Bool

    var id: String { manifestItem.id }
    var title: String { manifestItem.title ?? "Workshop \(manifestItem.id)" }
    var kind: WallpaperKind { WallpaperKind(projectValue: manifestItem.type) }
    var contentRating: WallpaperContentRating {
        WallpaperContentRating(projectValue: manifestItem.contentRating)
    }
}

@MainActor
@Observable
final class AppModel {
    typealias HostManifestLoader = @Sendable (PairedHost) async throws -> CompanionManifest
    typealias HostPairingVerifier = @Sendable (URL, String) async throws -> CompanionManifest

    var selectedTab: AppTab = .home
    var presentedSheet: AppSheet?
    var projects: [WallpaperProject] = []
    var remoteWallpapers: [RemoteWallpaper] = []
    var pendingAcquisitions: [PendingAcquisition]
    var settings: AppSettings {
        didSet {
            AppPersistence.saveSettings(settings, defaults: defaults)
            enforceContentPolicy()
        }
    }
    var pairedHost: PairedHost?
    var favoriteIDs: Set<String>
    var hiddenIDs: Set<String>
    /// The last item the person explicitly opened in KEIRA's preview studio.
    /// This is navigation history, not the device's active system wallpaper.
    var lastPreviewedProjectID: String?
    var syncProgressByItem: [String: CompanionSyncProgress] = [:]
    var isLoadingLibrary = false
    var isRefreshingHost = false
    var hostStatusMessage: String?
    var lastHostRefreshAt: Date?
    var notice: AppNotice?
    var presentedPlayer: ProjectPresentation?
    var pendingSheetAfterPlayerDismissal: AppSheet?
    var pendingWorkshopInput: String?
    /// Custom-scheme URLs are untrusted external input and must be consumed as
    /// prefill-only UI state. The in-app scanner never writes this property.
    var pendingExternalPairingInvite: PairingInvite?

    @ObservationIgnored private let credentialStore: CredentialStore
    @ObservationIgnored private let workshopClient: SteamWorkshopClient
    @ObservationIgnored private let localLibrary: LocalWallpaperLibrary
    @ObservationIgnored private let hostManifestLoader: HostManifestLoader?
    @ObservationIgnored private let hostPairingVerifier: HostPairingVerifier?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let companionSession: URLSession
    @ObservationIgnored private var hostItems: [CompanionManifestItem] = []
    @ObservationIgnored private var hostGeneration: UInt64 = 0
    @ObservationIgnored private var activeRefreshGeneration: UInt64?
    @ObservationIgnored private var activeDownloadIDs: Set<String> = []
    @ObservationIgnored private var activeAcquisitionIDs: Set<String> = []
    @ObservationIgnored private var remoteArtworkCache: [String: Data] = [:]
    @ObservationIgnored private var remoteArtworkRecency: [String] = []
    @ObservationIgnored private var remoteArtworkTasks: [String: Task<Data?, Never>] = [:]

    private static let maximumRemoteArtworkEntries = 128

    init(
        credentialStore: CredentialStore = CredentialStore(),
        workshopClient: SteamWorkshopClient = SteamWorkshopClient(),
        hostManifestLoader: HostManifestLoader? = nil,
        hostPairingVerifier: HostPairingVerifier? = nil,
        companionSession: URLSession? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.credentialStore = credentialStore
        self.workshopClient = workshopClient
        self.hostManifestLoader = hostManifestLoader
        self.hostPairingVerifier = hostPairingVerifier
        self.defaults = defaults
        self.companionSession = companionSession ?? CompanionClient.makeSession()
        localLibrary = LocalWallpaperLibrary(roots: [AppPaths.workshopRoot])
        settings = AppPersistence.loadSettings(defaults: defaults)
        pairedHost = AppPersistence.loadPairedHost(defaults: defaults)
        favoriteIDs = AppPersistence.loadFavorites(defaults: defaults)
        hiddenIDs = AppPersistence.loadHidden(defaults: defaults)
        pendingAcquisitions = AppPersistence.loadPending(defaults: defaults)
    }

    var lastPreviewedProject: WallpaperProject? {
        guard let lastPreviewedProjectID else { return nil }
        return filteredProjects.first { $0.id == lastPreviewedProjectID }
    }

    var filteredProjects: [WallpaperProject] {
        projects.filter { project in
            !hiddenIDs.contains(project.id)
                && (settings.allowsMatureContent || project.contentRating == .everyone)
        }
    }

    var hasSteamAPIKey: Bool {
        (try? credentialStore.read(account: CredentialAccount.steamAPIKey))?.isEmpty == false
    }

    var pairingTokenExists: Bool {
        (try? credentialStore.read(account: CredentialAccount.companionToken))?.isEmpty == false
    }

    func start() async {
        try? AppPaths.pruneExportSessions()
        await refreshLocalLibrary()
        if settings.automaticallyCheckHost, pairedHost != nil {
            await refreshHost(showErrors: false)
        }
    }

    func openWorkshopInput(_ input: String) {
        do {
            let identifier = try WorkshopIdentifier(parsing: input)
            pendingWorkshopInput = identifier.rawValue
            selectedTab = .discover
            presentedSheet = .acquire
        } catch {
            notice = AppNotice(
                kind: .error,
                title: "Invalid Workshop link",
                message: error.localizedDescription
            )
        }
    }

    func openURL(_ url: URL) {
        guard url.scheme?.lowercased() == "keira" else { return }
        if url.host?.lowercased() == PairingInvite.route {
            do {
                pendingExternalPairingInvite = try PairingInvite(url: url)
                presentedSheet = .pairHost
            } catch {
                pendingExternalPairingInvite = nil
                notice = AppNotice(
                    kind: .error,
                    title: "Invalid pairing link",
                    message: error.localizedDescription
                )
            }
            return
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryID = components?.queryItems?.first(where: { $0.name == "id" })?.value
        let pathID = url.pathComponents.last.flatMap { $0 == "/" ? nil : $0 }
        guard let input = queryID ?? pathID, !input.isEmpty else {
            notice = AppNotice(
                kind: .error,
                title: "Missing Workshop ID",
                message: "Use keira://workshop/1234567890 or keira://add?id=1234567890."
            )
            return
        }
        openWorkshopInput(input)
    }

    func refreshLocalLibrary() async {
        isLoadingLibrary = true
        let result = await localLibrary.scan()
        projects = result.projects
        favoriteIDs.formIntersection(Set(projects.map(\.id)))
        AppPersistence.saveFavorites(favoriteIDs, defaults: defaults)
        applyRemoteContentPolicy()
        if !filteredProjects.contains(where: { $0.id == lastPreviewedProjectID }) {
            lastPreviewedProjectID = nil
        }
        isLoadingLibrary = false
    }

    func project(id: String) -> WallpaperProject? {
        filteredProjects.first { $0.id == id }
    }

    func play(_ project: WallpaperProject) {
        guard settings.allowsMatureContent || project.contentRating == .everyone else { return }
        lastPreviewedProjectID = project.id
        presentedPlayer = ProjectPresentation(projectID: project.id)
    }

    func toggleFavorite(_ project: WallpaperProject) {
        if favoriteIDs.contains(project.id) { favoriteIDs.remove(project.id) }
        else { favoriteIDs.insert(project.id) }
        AppPersistence.saveFavorites(favoriteIDs, defaults: defaults)
    }

    func isFavorite(_ project: WallpaperProject) -> Bool {
        favoriteIDs.contains(project.id)
    }

    func deleteFromThisIPhone(_ project: WallpaperProject) async {
        do {
            try await localLibrary.remove(project)
            favoriteIDs.remove(project.id)
            AppPersistence.saveFavorites(favoriteIDs, defaults: defaults)
            if lastPreviewedProjectID == project.id { lastPreviewedProjectID = nil }
            if presentedPlayer?.projectID == project.id { presentedPlayer = nil }
            await refreshLocalLibrary()
            notice = AppNotice(
                kind: .success,
                title: "Deleted from This iPhone",
                message: "\(project.title) was removed from the on-device library."
            )
        } catch {
            notice = AppNotice(
                kind: .error,
                title: "Couldn’t Delete Wallpaper",
                message: error.localizedDescription
            )
        }
    }

    func hideWallpaper(id: String) {
        hiddenIDs.insert(id)
        AppPersistence.saveHidden(hiddenIDs, defaults: defaults)
        enforceContentPolicy()
    }

    func restoreHiddenWallpapers() {
        hiddenIDs.removeAll()
        AppPersistence.saveHidden(hiddenIDs, defaults: defaults)
        enforceContentPolicy()
    }

    func pairHost(
        address: String,
        token rawToken: String,
        displayName rawDisplayName: String? = nil
    ) async throws {
        guard let enteredURL = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw CompanionClientError.invalidEndpoint("enter a complete URL")
        }
        let baseURL = try CompanionClient.validate(baseURL: enteredURL)
        let token = try CredentialStore.validatePairingToken(rawToken)
        let displayName = try rawDisplayName.map(PairingInvite.validateDisplayName)
        // The authenticated protocol/app identity check must succeed before
        // either the address or bearer credential is persisted.
        let manifest: CompanionManifest
        if let hostPairingVerifier {
            manifest = try await hostPairingVerifier(baseURL, token)
            guard manifest.protocolVersion == CompanionClient.protocolVersion,
                  manifest.appId == CompanionClient.wallpaperEngineAppID else {
                throw CompanionClientError.invalidResponse
            }
        } else {
            let client = try CompanionClient(
                baseURL: baseURL,
                token: token,
                destinationRoot: AppPaths.workshopRoot,
                session: companionSession
            )
            manifest = try await client.fetchManifest()
        }
        try credentialStore.save(token, account: CredentialAccount.companionToken)
        invalidateHostRefresh()
        pairedHost = PairedHost(
            baseURL: baseURL,
            displayName: displayName ?? baseURL.host ?? "Keira Desktop"
        )
        clearRemoteArtwork()
        hostItems = manifest.items
        applyRemoteContentPolicy()
        lastHostRefreshAt = Date()
        hostStatusMessage = "Connected · \(manifest.items.count) projects available"
        AppPersistence.savePairedHost(pairedHost, defaults: defaults)
        pendingExternalPairingInvite = nil
    }

    func forgetHost() {
        invalidateHostRefresh()
        try? credentialStore.delete(account: CredentialAccount.companionToken)
        pairedHost = nil
        hostItems = []
        remoteWallpapers = []
        clearRemoteArtwork()
        hostStatusMessage = nil
        lastHostRefreshAt = nil
        AppPersistence.savePairedHost(nil, defaults: defaults)
    }

    func saveSteamAPIKey(_ rawKey: String) throws {
        let key = try CredentialStore.validateSteamAPIKey(rawKey)
        try credentialStore.save(key, account: CredentialAccount.steamAPIKey)
    }

    func removeSteamAPIKey() {
        try? credentialStore.delete(account: CredentialAccount.steamAPIKey)
    }

    func lookupWorkshop(_ source: String) async throws -> SteamWorkshopMetadata {
        let identifier = try WorkshopIdentifier(parsing: source)
        let metadata = try await workshopClient.details(for: identifier)
        guard settings.allowsMatureContent || metadata.contentRating == .everyone else {
            throw SteamWorkshopError.matureContentDisabled
        }
        return metadata
    }

    func acquire(_ metadata: SteamWorkshopMetadata) async throws {
        let itemID = metadata.id.rawValue
        guard activeAcquisitionIDs.insert(itemID).inserted else { return }
        defer { activeAcquisitionIDs.remove(itemID) }
        guard let client = try makeCompanionClient() else {
            throw CompanionClientError.invalidEndpoint(
                "pair a Keira desktop under Settings to import the complete project"
            )
        }
        syncProgressByItem[itemID] = CompanionSyncProgress(
            phase: .requestingDesktop,
            itemID: itemID,
            completedBytes: 0,
            totalBytes: 0
        )
        var shouldClearProgress = true
        defer {
            if shouldClearProgress {
                syncProgressByItem[itemID] = CompanionSyncProgress(
                    phase: .failed,
                    itemID: itemID,
                    completedBytes: 0,
                    totalBytes: 0
                )
                scheduleProgressRemoval(
                    itemID: itemID,
                    expectedPhase: .failed,
                    after: .seconds(10)
                )
            }
        }
        if let key = try credentialStore.read(account: CredentialAccount.steamAPIKey) {
            // Legacy phone-side automation is best effort. The paired desktop
            // owns the durable request and must still receive it if Steam's
            // experimental endpoint changes or the mobile key is stale.
            try? await workshopClient.subscribe(to: metadata.id, apiKey: key)
        }

        let acquisition = try await client.requestAcquisition(metadata.id)
        guard acquisition.state != .unsupported else {
            throw CompanionClientError.requestEndpointUnavailable
        }
        if !pendingAcquisitions.contains(where: { $0.itemID == metadata.id }) {
            pendingAcquisitions.append(PendingAcquisition(itemID: metadata.id, requestedAt: Date()))
            AppPersistence.savePending(pendingAcquisitions, defaults: defaults)
        }
        var status = acquisition
        if status.state != .available {
            syncProgressByItem[itemID] = CompanionSyncProgress(
                phase: .waitingForSteam,
                itemID: itemID,
                completedBytes: 0,
                totalBytes: 0
            )
            notice = AppNotice(
                kind: .information,
                title: "Desktop import started",
                message: "Keira on your desktop is waiting for Steam. This iPhone will begin the verified transfer automatically when the project is ready."
            )
            for _ in 0 ..< 720 {
                try await Task.sleep(for: .seconds(5))
                status = try await client.acquisitionStatus(metadata.id)
                if status.state == .available { break }
            }
        }
        guard status.state == .available else {
            throw CompanionClientError.acquisitionTimedOut(itemID)
        }
        shouldClearProgress = false
        try await download(metadata.id, requestDesktopPreparation: false)
    }

    func isInstalled(_ metadata: SteamWorkshopMetadata) -> Bool {
        projects.contains { $0.id == metadata.id.rawValue }
    }

    func download(
        _ identifier: WorkshopIdentifier,
        requestDesktopPreparation: Bool = true
    ) async throws {
        guard activeDownloadIDs.insert(identifier.rawValue).inserted else { return }
        let itemID = identifier.rawValue
        syncProgressByItem[itemID] = CompanionSyncProgress(
            phase: requestDesktopPreparation ? .requestingDesktop : .fetchingManifest,
            itemID: itemID,
            completedBytes: 0,
            totalBytes: 0
        )
        defer {
            activeDownloadIDs.remove(itemID)
        }
        do {
            guard let client = try makeCompanionClient() else {
                throw CompanionClientError.invalidEndpoint("pair a Keira host first")
            }
            if requestDesktopPreparation {
                // Library items can begin directly from this entry point, so
                // they still need one explicit on-demand rendition request.
                let acquisition = try await client.requestAcquisition(identifier)
                guard acquisition.state == .available else {
                    throw CompanionClientError.itemUnavailable(itemID)
                }
                syncProgressByItem[itemID] = CompanionSyncProgress(
                    phase: .fetchingManifest,
                    itemID: itemID,
                    completedBytes: 0,
                    totalBytes: 0
                )
            }
            let project = try await client.sync(itemID: identifier) { [weak self] progress in
                self?.publishSyncProgress(progress)
            }
            pendingAcquisitions.removeAll { $0.itemID == identifier }
            AppPersistence.savePending(pendingAcquisitions, defaults: defaults)
            await refreshLocalLibrary()
            let isVisible = settings.allowsMatureContent || project.contentRating == .everyone
            notice = AppNotice(
                kind: .success,
                title: "Ready on iPhone",
                message: isVisible
                    ? "\(project.title) is now in your Keira library."
                    : "The wallpaper was downloaded and remains hidden by your mature-content setting."
            )
            hostStatusMessage = "Imported \(project.title)"
            scheduleProgressRemoval(
                itemID: itemID,
                expectedPhase: .complete,
                after: .seconds(3)
            )
        } catch {
            syncProgressByItem[itemID] = CompanionSyncProgress(
                phase: .failed,
                itemID: itemID,
                completedBytes: 0,
                totalBytes: 0
            )
            scheduleProgressRemoval(
                itemID: itemID,
                expectedPhase: .failed,
                after: .seconds(10)
            )
            throw error
        }
    }

    private func publishSyncProgress(_ progress: CompanionSyncProgress) {
        if let current = syncProgressByItem[progress.itemID],
           syncPhaseRank(progress.phase) < syncPhaseRank(current.phase) {
            return
        }
        syncProgressByItem[progress.itemID] = progress
    }

    private func scheduleProgressRemoval(
        itemID: String,
        expectedPhase: CompanionSyncProgress.Phase,
        after duration: Duration
    ) {
        Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self,
                  self.syncProgressByItem[itemID]?.phase == expectedPhase else { return }
            self.syncProgressByItem.removeValue(forKey: itemID)
        }
    }

    func syncPhaseRank(_ phase: CompanionSyncProgress.Phase) -> Int {
        switch phase {
        case .requestingDesktop: 0
        case .waitingForSteam: 1
        case .fetchingManifest: 2
        case .downloading: 3
        case .verifying: 4
        case .installing: 5
        case .complete: 6
        case .failed: 7
        }
    }

    func remoteArtworkData(for remote: RemoteWallpaper) async -> Data? {
        let cacheKey = "\(remote.id):\(remote.manifestItem.manifestId)"
        if let cached = remoteArtworkCache[cacheKey] {
            touchRemoteArtwork(cacheKey)
            return cached
        }
        if let task = remoteArtworkTasks[cacheKey] {
            return await task.value
        }
        guard let client = try? makeCompanionClient() else { return nil }
        let item = remote.manifestItem
        let task = Task<Data?, Never> {
            for attempt in 0 ..< 2 {
                if Task.isCancelled { return nil }
                if let data = try? await client.previewData(for: item) { return data }
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(250)) }
            }
            return nil
        }
        remoteArtworkTasks[cacheKey] = task
        let data = await task.value
        remoteArtworkTasks.removeValue(forKey: cacheKey)
        guard let data else { return nil }
        while remoteArtworkCache.count >= Self.maximumRemoteArtworkEntries,
              let oldest = remoteArtworkRecency.first {
            remoteArtworkCache.removeValue(forKey: oldest)
            remoteArtworkRecency.removeFirst()
        }
        remoteArtworkCache[cacheKey] = data
        touchRemoteArtwork(cacheKey)
        return data
    }

    private func touchRemoteArtwork(_ key: String) {
        remoteArtworkRecency.removeAll { $0 == key }
        remoteArtworkRecency.append(key)
    }

    private func pruneRemoteArtwork(for items: [CompanionManifestItem]) {
        let retained = Set(items.map { "\($0.id):\($0.manifestId)" })
        remoteArtworkCache = remoteArtworkCache.filter { retained.contains($0.key) }
        remoteArtworkRecency.removeAll { !retained.contains($0) }
        let discardedTasks = remoteArtworkTasks.keys.filter { !retained.contains($0) }
        for key in discardedTasks {
            remoteArtworkTasks[key]?.cancel()
            remoteArtworkTasks.removeValue(forKey: key)
        }
    }

    private func clearRemoteArtwork() {
        remoteArtworkCache.removeAll(keepingCapacity: true)
        remoteArtworkRecency.removeAll(keepingCapacity: true)
        for task in remoteArtworkTasks.values { task.cancel() }
        remoteArtworkTasks.removeAll(keepingCapacity: true)
    }

    func desktopCropPreview(for project: WallpaperProject) async throws -> Data {
        guard let identifier = project.workshopID else {
            throw CompanionClientError.itemUnavailable(project.id)
        }
        guard let client = try makeCompanionClient() else {
            throw CompanionClientError.invalidEndpoint("pair a Keira desktop first")
        }
        return try await client.cropPreviewData(for: identifier)
    }

    func isDownloadingFromDesktop(_ itemID: String) -> Bool {
        activeDownloadIDs.contains(itemID)
    }

    /// Publishes feedback in the same run-loop turn as the user's tap. The
    /// network task starts immediately afterwards, but Library must never look
    /// inert while Swift concurrency schedules that work.
    func prepareDesktopDownloadUI(itemID: String) {
        syncProgressByItem[itemID] = CompanionSyncProgress(
            phase: .requestingDesktop,
            itemID: itemID,
            completedBytes: 0,
            totalBytes: 0
        )
    }

    func refreshHost(showErrors: Bool = true) async {
        guard let host = pairedHost else {
            hostStatusMessage = "Pair a desktop to sync complete projects."
            return
        }
        let generation = hostGeneration
        guard activeRefreshGeneration != generation else { return }
        activeRefreshGeneration = generation
        isRefreshingHost = true
        hostStatusMessage = "Connecting to \(host.displayName)…"
        defer {
            if activeRefreshGeneration == generation {
                activeRefreshGeneration = nil
                isRefreshingHost = false
            }
        }

        do {
            let manifest: CompanionManifest
            if let hostManifestLoader {
                manifest = try await hostManifestLoader(host)
            } else {
                guard let client = try makeCompanionClient(for: host) else { return }
                manifest = try await client.fetchManifest()
            }
            guard generation == hostGeneration, pairedHost == host else { return }
            hostItems = manifest.items
            pruneRemoteArtwork(for: manifest.items)
            applyRemoteContentPolicy()
            lastHostRefreshAt = Date()
            hostStatusMessage = "Connected · \(manifest.items.count) projects available"
        } catch is CancellationError {
            return
        } catch {
            if showErrors, generation == hostGeneration, pairedHost == host {
                hostStatusMessage = "Couldn’t reach \(host.displayName): \(error.localizedDescription)"
                notice = AppNotice(
                    kind: .error,
                    title: "Host unavailable",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func makeCompanionClient() throws -> CompanionClient? {
        guard let pairedHost else { return nil }
        return try makeCompanionClient(for: pairedHost)
    }

    private func makeCompanionClient(for host: PairedHost) throws -> CompanionClient? {
        guard let token = try credentialStore.read(account: CredentialAccount.companionToken) else {
            throw CompanionClientError.invalidToken
        }
        return try CompanionClient(
            baseURL: host.baseURL,
            token: token,
            destinationRoot: AppPaths.workshopRoot,
            session: companionSession
        )
    }

    private func invalidateHostRefresh() {
        hostGeneration &+= 1
        activeRefreshGeneration = nil
        isRefreshingHost = false
    }

    private func enforceContentPolicy() {
        applyRemoteContentPolicy()
        let allowedIDs = Set(filteredProjects.map(\.id))
        if let lastPreviewedProjectID, !allowedIDs.contains(lastPreviewedProjectID) {
            self.lastPreviewedProjectID = nil
        }
        if let presentedPlayer, !allowedIDs.contains(presentedPlayer.projectID) {
            self.presentedPlayer = nil
        }
        if case .export(let projectID) = pendingSheetAfterPlayerDismissal,
           !allowedIDs.contains(projectID) {
            pendingSheetAfterPlayerDismissal = nil
        }
        if case .export(let projectID) = presentedSheet,
           !allowedIDs.contains(projectID) {
            presentedSheet = nil
        }
    }

    private func applyRemoteContentPolicy() {
        let desktopRootPath = AppPaths.workshopRoot.standardizedFileURL.path + "/"
        let downloadedIDs = Set(projects.compactMap { project in
            project.directoryURL.standardizedFileURL.path.hasPrefix(desktopRootPath)
                ? project.id
                : nil
        })
        remoteWallpapers = hostItems.compactMap { item in
            let remote = RemoteWallpaper(
                manifestItem: item,
                isDownloaded: downloadedIDs.contains(item.id)
            )
            guard !hiddenIDs.contains(remote.id),
                  settings.allowsMatureContent || remote.contentRating == .everyone else {
                return nil
            }
            return remote
        }
    }
}

private enum CredentialAccount {
    static let companionToken = "companion-token"
    static let steamAPIKey = "steam-api-key"
}
