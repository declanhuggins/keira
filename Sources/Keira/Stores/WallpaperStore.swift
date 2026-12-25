import AppKit
import Foundation
import Observation
import OSLog
import UniformTypeIdentifiers

enum LibraryFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case favorites
    case scene
    case web
    case video
    case image
    case hidden

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All Wallpapers"
        case .favorites: "Favorites"
        case .scene: "Scene"
        case .web: "Web"
        case .video: "Video"
        case .image: "Image"
        case .hidden: "Hidden"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "square.grid.2x2"
        case .favorites: "heart.fill"
        case .scene: WallpaperKind.scene.systemImage
        case .web: WallpaperKind.web.systemImage
        case .video: WallpaperKind.video.systemImage
        case .image: WallpaperKind.image.systemImage
        case .hidden: "eye.slash"
        }
    }
}

struct UserNotice: Equatable {
    enum Style { case info, success, warning, error }
    enum Context: Equatable { case nativeLockScreenSetup }

    let message: String
    let style: Style
    let context: Context?

    init(message: String, style: Style, context: Context? = nil) {
        self.message = message
        self.style = style
        self.context = context
    }

    var automaticDismissalDelay: Duration? {
        switch style {
        case .info: .seconds(4)
        case .success: .seconds(3)
        case .warning, .error: nil
        }
    }
}

/// Renderer-agnostic state for the most recent Apply request. Selection is a
/// separate library concern: a highlighted card can remain selected while a
/// different wallpaper is still loading or active.
enum WallpaperApplyLifecycle: Equatable, Sendable {
    case idle
    case loading(projectID: String)
    case active(projectID: String)
    case failed(projectID: String, message: String)

    var projectID: String? {
        switch self {
        case .idle:
            nil
        case let .loading(projectID), let .active(projectID), let .failed(projectID, _):
            projectID
        }
    }

    var isLoading: Bool {
        if case .loading = self { true } else { false }
    }

    var isActive: Bool {
        if case .active = self { true } else { false }
    }

    var failureMessage: String? {
        if case let .failed(_, message) = self { message } else { nil }
    }
}

private struct NativeSceneIntegrationPreparation: Sendable {
    let representativeImageURL: URL?
    let publishedEntryID: String
}

private enum StartupProjectParseResult: Sendable {
    case success(WallpaperProject)
    case failure(String)
}

private struct LibraryPreviewFingerprint: Equatable, Sendable {
    let sourcePath: String?
    let projectKind: WallpaperKind
    let modificationDate: Date?
    let fileSize: UInt64?
    let fileNumber: UInt64?
}

private struct ResolvedLibraryRefresh: Sendable {
    let metadataByProjectID: [String: LibraryProjectMetadata]
    let previewFingerprintsByProjectID: [String: LibraryPreviewFingerprint]
    let defaultPropertyValuesByProjectID: [String: [String: JSONValue]]
    let updatedProjectIndex: [String: Int]?
    var projectsChanged: Bool { updatedProjectIndex != nil }
    let metadataChanged: Bool
    let previewFingerprintsChanged: Bool
}

private struct SceneRuntimeAvailabilityRequest: Equatable, Sendable {
    let runtimePath: String
    let assetsPath: String
    let customLibraryRoots: [URL]
}

@MainActor
@Observable
final class WallpaperStore {
    enum SystemIntegrationAction: Equatable {
        case syncStaticDesktop
        case publishNative
    }

    /// Static NSWorkspace synchronization selects Apple's image provider. It
    /// may run before first native publication, but never after a native publish
    /// and never while Keira already owns (or may own) the active Desktop.
    nonisolated static func systemIntegrationActions(
        syncSystemWallpaper: Bool,
        syncScreenSaver: Bool,
        extensionIsAvailable: Bool,
        preserveNativeDesktop: Bool,
        allowsStaticDesktopSynchronization: Bool = true
    ) -> [SystemIntegrationAction] {
        let wantsNative = syncScreenSaver && extensionIsAvailable
        let syncStatic = syncSystemWallpaper && allowsStaticDesktopSynchronization
            && !preserveNativeDesktop
        var actions: [SystemIntegrationAction] = []
        if syncStatic { actions.append(.syncStaticDesktop) }
        if wantsNative { actions.append(.publishNative) }
        return actions
    }

    /// Once the renderer has accepted a wallpaper, backup, screen-saver, and
    /// native-provider updates are background maintenance. They must not put
    /// the already-visible wallpaper back into a loading state.
    nonisolated static func lifecycleWhileUpdatingSystemIntegrations(
        for projectID: String
    ) -> WallpaperApplyLifecycle {
        .active(projectID: projectID)
    }

    nonisolated private static let logger = Logger(subsystem: "com.keiraengine.keira", category: "LibraryLifecycle")
    private(set) var projects: [WallpaperProject] = []
    private(set) var visibleProjects: [WallpaperProject] = []
    private(set) var visibleProjectsGeneration: UInt64 = 0
    private(set) var libraryContentGeneration: UInt64 = 0
    var selectedProjectID: String? {
        didSet {
            if selectedProjectID != oldValue {
                retainedWorkshopProject = nil
                selectedApplyAvailability = nil
            }
        }
    }
    private var retainedWorkshopProject: WallpaperProject?

    // Steam can delete the files before its subscription response arrives.
    // Retain only an inspector fallback. Never offer a vanished project for playback.
    func retainWorkshopSelection(_ project: WallpaperProject) {
        guard selectedProjectID == project.id, let id = project.workshopID,
              WorkshopLinks(id) != nil, isContentVisible(project) else { return }
        retainedWorkshopProject = project
    }

    func releaseWorkshopSelection(_ id: String) {
        if retainedWorkshopProject?.workshopID == id { retainedWorkshopProject = nil }
    }

    var removedWorkshopSelection: WallpaperProject? {
        guard let project = retainedWorkshopProject, project.id == selectedProjectID,
              projectIndexByID[project.id] == nil, isContentVisible(project) else { return nil }
        return project
    }

    @ObservationIgnored var wallpaperDrag: LibraryWallpaperDrag?
    private(set) var selectedProjectIDs: Set<String> = []
    let titleIndex = WallpaperTitleIndex()
    var searchText = "" {
        didSet { rebuildVisibleProjects() }
    }
    var libraryFilter: LibraryFilter = .all {
        didSet {
            if selectedLibraryPlaylistID != nil {
                selectedLibraryPlaylistID = nil
            } else {
                rebuildVisibleProjects()
            }
        }
    }
    private(set) var selectedLibraryPlaylistID: UUID? {
        didSet { rebuildVisibleProjects() }
    }
    var libraryQuery = LibraryQuery.libraryDefault {
        didSet {
            if libraryQuery.sortField != oldValue.sortField {
                settings.librarySortField = libraryQuery.sortField
            }
            if libraryQuery.sortDirection != oldValue.sortDirection {
                settings.librarySortDirection = libraryQuery.sortDirection
            }
            rebuildVisibleProjects()
        }
    }
    private(set) var favoriteProjectIDs: Set<String> = []
    private(set) var hiddenProjectIDs: Set<String> = []
    private(set) var projectMetadataByID: [String: LibraryProjectMetadata] = [:]
    private(set) var libraryFilterCounts: [LibraryFilter: Int] = Dictionary(
        uniqueKeysWithValues: LibraryFilter.allCases.map { ($0, 0) }
    )
    private(set) var availableContentRatings: [WallpaperContentRating] = []
    private(set) var availableTags: [String] = []
    var rotatingFavoriteID: String?
    private(set) var playlistSnapshot: PlaylistLibrarySnapshot = .empty
    private(set) var playlistMessage: String?
    private(set) var playlistsAreEditable = true
    private(set) var isRefreshing = false
    private(set) var isUnpacking = false
    private var pendingScene: SceneApplyHandoff.Request?
    @ObservationIgnored private var canWithdrawSceneSelection = false
    var applyingSceneProjectID: String? { pendingScene?.project.id }
    private(set) var isCompanionSyncing = false
    private(set) var companionSyncProgress: CompanionSyncProgress?
    private(set) var companionSyncMessage: String?
    // Menu replay is session-only. Stop must still clear restoration and rotation.
    private(set) var stoppedProjectID: String?
    private(set) var appliedProjectID: String? {
        didSet {
            if appliedProjectID != oldValue { pictureMonitor = nil }
            if appliedProjectID != nil { stoppedProjectID = nil }
        }
    }
    private(set) var applyLifecycle: WallpaperApplyLifecycle = .idle
    private(set) var launchesAtLogin = LaunchAtLoginController().isEnabled
    private(set) var notice: UserNotice? {
        didSet { scheduleNoticeDismissal() }
    }
    private(set) var propertyValues: [String: [String: JSONValue]] = [:]
    private var wallpaperPresets: WallpaperPresetPersistence.Library = [:]
    private(set) var wallpaperPresetLoadError: String?
    private(set) var presentationValues: [String: WallpaperPresentation] = [:]
    private(set) var applicationRules: ApplicationRuleSet = .empty
    private(set) var applicationRulesMessage: String?
    private(set) var applicationRulesAreEditable = true
    private(set) var systemReduceMotionEnabled =
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private(set) var sceneRuntimeAvailability = SceneRuntimeAvailability(
        runtimeApplicationURL: nil,
        assetsDirectoryURL: nil,
        rendererComponent: nil,
        runtimeRejectionReason: nil,
        supportsStandaloneScenes: false
    )
    private(set) var isSceneRuntimeAvailabilityResolved = false

    let workshopAcquisition = WorkshopAcquisition()
    let settings: UserSettings
    let cacheNetworkPreferences: CacheNetworkPreferences

    @ObservationIgnored private let locator = SteamLibraryLocator()
    @ObservationIgnored private let scanner: LibraryScanner
    @ObservationIgnored private let discoverInstalledLibraries: Bool
    @ObservationIgnored private let macOSWallpaperDiscoverer: @Sendable () -> [WallpaperProject]
    @ObservationIgnored private let startupProjectLoader: @Sendable (URL) throws -> WallpaperProject
    @ObservationIgnored private let startupReadiness: @MainActor () async -> Void
    @ObservationIgnored private let propertyPersistence: WallpaperPropertyPersistence
    @ObservationIgnored private let wallpaperPresetPersistence: WallpaperPresetPersistence
    @ObservationIgnored private let presentationPersistence: WallpaperPresentationPersistence
    @ObservationIgnored private let applicationRulesPersistence: ApplicationRulesPersistence
    @ObservationIgnored private let favoritesPersistence: WallpaperFavoritesPersistence
    @ObservationIgnored private let hiddenPersistence: WallpaperHiddenPersistence
    @ObservationIgnored let playlistPersistence: PlaylistPersistence
    @ObservationIgnored let playlistRotationEngine = PlaylistRotationEngine()
    @ObservationIgnored private let metadataResolver = LibraryProjectMetadataResolver()
    @ObservationIgnored private let launchAtLoginController = LaunchAtLoginController()
    @ObservationIgnored private let screenSaverInstaller = ScreenSaverInstaller()
    @ObservationIgnored private let screenSaverHandoff: ScreenSaverHandoffWriter
    @ObservationIgnored private let systemWallpaperSynchronizer = SystemWallpaperSynchronizer()
    @ObservationIgnored private let appleAerialMediaCache = AppleAerialMediaCache()
    @ObservationIgnored let appleDesktopPictureMediaCache = AppleDesktopPictureMediaCache()
    @ObservationIgnored private var pictureMonitor: ApplePictureMonitor?
    @ObservationIgnored private let nativeWallpaperPublisher: NativeWallpaperExtensionPublisher
    @ObservationIgnored private let mobileRenditionRenderer = DesktopMobileRenditionRenderer()
    @ObservationIgnored let desktopController: DesktopWindowController
    @ObservationIgnored let sceneRuntime: SceneRuntimeCoordinator
    @ObservationIgnored private let policyMonitor: PlaybackPolicyMonitor
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var startupRestoreTask: Task<Void, Never>?
    @ObservationIgnored private var companionSyncTask: Task<Void, Never>?
    @ObservationIgnored private var preparation = DesktopScenePreparation()
    @ObservationIgnored private var preparationWorker: Task<Void, Never>?
    @ObservationIgnored private let sceneHandoff = SceneApplyHandoff()
    @ObservationIgnored private var appleMediaApplyTask: Task<Void, Never>?
    @ObservationIgnored private var scenePropertyUpdateTask: Task<Void, Never>?
    @ObservationIgnored private lazy var nativePresentationUpdates = LivePresentationUpdates {
        [nativeWallpaperPublisher] id, presentation in
        try? await nativeWallpaperPublisher.updatePresentation(projectID: id, presentation: presentation)
    }
    @ObservationIgnored private var nativeActivationRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var nativeSetupRepairTask: Task<Void, Never>?
    @ObservationIgnored private var nativeStartupRepairTask: Task<Void, Never>?
    @ObservationIgnored private var sceneRuntimeAvailabilityTask: Task<Void, Never>?
    @ObservationIgnored private var sceneRuntimeAvailabilityRequest:
        SceneRuntimeAvailabilityRequest?
    @ObservationIgnored private var sceneRuntimeAvailabilityGeneration = UUID()
    @ObservationIgnored private var sceneApplyGeneration = UUID()
    @ObservationIgnored private var appleMediaApplyGeneration = UUID()
    @ObservationIgnored private var systemIntegrationTask: Task<Void, Never>?
    @ObservationIgnored private var systemIntegrationGeneration = UUID()
    @ObservationIgnored private var noticeDismissalTask: Task<Void, Never>?
    // Renderers need a complete property map. Disk holds only choices that
    // differ from the manifest, including choices for temporarily absent projects.
    @ObservationIgnored private var propertyOverrides: [String: [String: JSONValue]] = [:]
    @ObservationIgnored private let propertyWriteQueue = DispatchQueue(
        label: "com.keiraengine.keira.wallpaper-properties", qos: .utility
    )
    @ObservationIgnored private var propertyPersistenceTask: Task<Void, Never>?
    @ObservationIgnored private var presentationPersistenceTask: Task<Void, Never>?
    @ObservationIgnored private var applicationRulesPersistenceTask: Task<Void, Never>?
    @ObservationIgnored private var lastCompanionSyncAttempt: Date?
    @ObservationIgnored private var systemReduceMotionObserver: NSObjectProtocol?
    @ObservationIgnored private var hasAttemptedRestore = false
    @ObservationIgnored private var needsStartupSelectionReconciliation = false
    @ObservationIgnored private var projectIndexByID: [String: Int] = [:]
    @ObservationIgnored private var visibleProjectIndexByID: [String: Int] = [:]
    @ObservationIgnored private var visibleProjectIDs: [String] = []
    private(set) var nativeWallpaperActivationPendingProjectID: String?
    @ObservationIgnored private var previewFingerprintsByProjectID:
        [String: LibraryPreviewFingerprint] = [:]
    @ObservationIgnored var selectionAnchorProjectID: String?
    @ObservationIgnored var playlistRotationTask: Task<Void, Never>?
    @ObservationIgnored var displayPlaylistRotationTasks: [String: Task<Void, Never>] = [:]
    // Current Scene selections include the active item of each display collection.
    @ObservationIgnored var displaySceneIDs: [String: String] = [:]
    @ObservationIgnored var displayApplyTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var isApplyingPlaylistSelection = false

    init(
        settings: UserSettings = UserSettings(),
        screenSaverHandoff: ScreenSaverHandoffWriter = ScreenSaverHandoffWriter(),
        playbackMonitor: PlaybackPolicyMonitor? = nil,
        desktopController: DesktopWindowController = DesktopWindowController(),
        sceneRuntime: SceneRuntimeCoordinator = SceneRuntimeCoordinator(),
        startsAutomatically: Bool = true,
        cacheNetworkPreferences: CacheNetworkPreferences = CacheNetworkPreferences(),
        propertyPersistence: WallpaperPropertyPersistence = WallpaperPropertyPersistence(),
        wallpaperPresetPersistence: WallpaperPresetPersistence? = nil,
        presentationPersistence: WallpaperPresentationPersistence = WallpaperPresentationPersistence(),
        applicationRulesPersistence: ApplicationRulesPersistence = ApplicationRulesPersistence(),
        favoritesPersistence: WallpaperFavoritesPersistence = WallpaperFavoritesPersistence(),
        hiddenPersistence: WallpaperHiddenPersistence = WallpaperHiddenPersistence(),
        playlistPersistence: PlaylistPersistence = PlaylistPersistence(),
        scanner: LibraryScanner = LibraryScanner(),
        discoverInstalledLibraries: Bool = true,
        macOSWallpaperDiscoverer: @escaping @Sendable () -> [WallpaperProject] = {
            MacOSWallpaperLibrary().discover()
        },
        startupProjectLoader: @escaping @Sendable (URL) throws -> WallpaperProject = { directory in
            try ProjectParser().parse(directoryURL: directory, mode: .playbackBootstrap)
        },
        startupReadiness: @escaping @MainActor () async -> Void = {
            while !NSApp.isRunning, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    ) {
        self.screenSaverHandoff = screenSaverHandoff
        if settings.lastAppliedProjectID?.hasPrefix("macos-screensaver:") == true {
            settings.lastAppliedProjectID = nil
            settings.lastAppliedDirectoryPath = nil
        }

        var initialLibraryQuery = LibraryQuery.libraryDefault
        if settings.showsMatureContent {
            initialLibraryQuery.selectedContentRatings.removeAll()
        }
        initialLibraryQuery.sortField = settings.librarySortField
        initialLibraryQuery.sortDirection = settings.librarySortDirection

        self.settings = settings
        self.cacheNetworkPreferences = cacheNetworkPreferences
        needsStartupSelectionReconciliation = settings.lastAppliedProjectID != nil
            || settings.lastAppliedDirectoryPath != nil
        libraryQuery = initialLibraryQuery
        self.scanner = scanner
        self.discoverInstalledLibraries = discoverInstalledLibraries
        self.macOSWallpaperDiscoverer = macOSWallpaperDiscoverer
        self.startupProjectLoader = startupProjectLoader
        self.startupReadiness = startupReadiness
        self.propertyPersistence = propertyPersistence
        self.wallpaperPresetPersistence = wallpaperPresetPersistence ?? WallpaperPresetPersistence(
            fileURL: propertyPersistence.fileURL.deletingLastPathComponent()
                .appendingPathComponent("wallpaper-presets.json", isDirectory: false)
        )
        self.presentationPersistence = presentationPersistence
        self.applicationRulesPersistence = applicationRulesPersistence
        self.favoritesPersistence = favoritesPersistence
        self.hiddenPersistence = hiddenPersistence
        self.playlistPersistence = playlistPersistence
        propertyOverrides = (try? propertyPersistence.load()) ?? [:]
        propertyValues = propertyOverrides
        do {
            wallpaperPresets = try self.wallpaperPresetPersistence.load()
        } catch {
            wallpaperPresetLoadError = error.localizedDescription
        }
        presentationValues = (try? presentationPersistence.load()) ?? [:]
        favoriteProjectIDs = (try? favoritesPersistence.load()) ?? []
        hiddenProjectIDs = (try? hiddenPersistence.load()) ?? []
        do {
            playlistSnapshot = try playlistPersistence.load()
        } catch {
            playlistSnapshot = .empty
            playlistMessage = error.localizedDescription
            playlistsAreEditable = false
        }
        let loadedApplicationRules: ApplicationRuleSet
        do {
            loadedApplicationRules = try applicationRulesPersistence.load()
            applicationRules = loadedApplicationRules
        } catch {
            loadedApplicationRules = .empty
            applicationRulesMessage = error.localizedDescription
            applicationRulesAreEditable = false
        }

        let nativeWallpaperPublisher = NativeWallpaperExtensionPublisher()
        self.desktopController = desktopController
        self.sceneRuntime = sceneRuntime
        self.nativeWallpaperPublisher = nativeWallpaperPublisher
        policyMonitor = playbackMonitor ?? PlaybackPolicyMonitor(
            preferences: settings.playbackPreferences,
            applicationRules: loadedApplicationRules,
            decisionHandler: { [weak desktopController, weak sceneRuntime] decision in
                let motionMode = decision.isScreenLocked
                    ? settings.lockScreenWallpaperMotion
                    : settings.desktopWallpaperMotion
                let resolveAction: (PlaybackPolicyAction) -> PlaybackPolicyAction = {
                    MotionPreferenceResolver.desktopPlaybackAction(
                        $0,
                        mode: motionMode,
                        respectsSystemReduceMotion: settings.respectsSystemReduceMotion,
                        systemReduceMotionEnabled:
                            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    )
                }
                let summaryAction = resolveAction(decision.action)
                let defaultAction = resolveAction(decision.defaultAction)
                let displayActions = decision.displayActions.mapValues(resolveAction)

                let systemReduceMotionEnabled =
                    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                let desktopAllowsMotion = MotionPreferenceResolver.allowsMotion(
                    mode: settings.desktopWallpaperMotion,
                    respectsSystemReduceMotion: settings.respectsSystemReduceMotion,
                    systemReduceMotionEnabled: systemReduceMotionEnabled
                )
                let lockScreenAllowsMotion = MotionPreferenceResolver.allowsMotion(
                    mode: settings.lockScreenWallpaperMotion,
                    respectsSystemReduceMotion: settings.respectsSystemReduceMotion,
                    systemReduceMotionEnabled: systemReduceMotionEnabled
                )
                let pauseWhenOccluded = switch settings.visibleApplicationBehavior {
                case .pause, .stopAndRelease: true
                case .keepRunning, .mute: false
                }
                let desktopOccluded = NSScreen.screens.first?.directDisplayID.map {
                    decision.isCoveredByAnotherApplication(displayID: $0)
                } ?? decision.isAnotherApplicationVisible
                Task {
                    try? await nativeWallpaperPublisher.updateMotionPreferences(
                        desktopAllowsMotion: desktopAllowsMotion,
                        lockScreenAllowsMotion: lockScreenAllowsMotion,
                        pauseWhenOccluded: pauseWhenOccluded,
                        desktopOccluded: desktopOccluded && !decision.isForced
                    )
                }

                desktopController?.applyPlaybackPolicy(
                    summaryAction: summaryAction,
                    defaultAction: defaultAction,
                    displayActions: displayActions,
                    batteryRenderLimits: decision.batteryRenderLimits,
                    isScreenLocked: decision.isScreenLocked
                )
                sceneRuntime?.applyPlaybackPolicy(
                    summaryAction: summaryAction,
                    defaultAction: defaultAction,
                    displayActions: displayActions,
                    batteryRenderLimits: decision.batteryRenderLimits,
                    isScreenLocked: decision.isScreenLocked
                )
            }
        )

        policyMonitor.contentDecisionHandler = { [weak self] decision in
            self?.applyApplicationRuleContent(decision?.contentAction)
        }

        desktopController.onRendererFailure = { [weak self] error in
            guard let self else { return }
            let failedProjectID = self.appliedProjectID ?? self.applyLifecycle.projectID
            self.invalidateSystemIntegrationUpdate()
            try? self.screenSaverHandoff.clear()
            self.policyMonitor.stop()
            self.appliedProjectID = nil
            self.settings.lastAppliedProjectID = nil
            self.settings.lastAppliedDirectoryPath = nil
            if let failedProjectID {
                self.applyLifecycle = .failed(
                    projectID: failedProjectID,
                    message: error.localizedDescription
                )
            } else {
                self.applyLifecycle = .idle
            }
            self.notice = UserNotice(
                message: "The live wallpaper stopped: \(error.localizedDescription)",
                style: .error
            )
        }
        desktopController.onRendererRebuildFailure = { [weak self] error in
            guard let self else { return }
            self.notice = UserNotice(
                message: "The display layout changed, but Keira could not prepare every replacement renderer. The last working wallpaper is still active: \(error.localizedDescription)",
                style: .warning
            )
        }
        desktopController.onScreenParametersChanged = { [weak self] in
            self?.displayTopologyDidChange()
        }
        sceneMediaSettingDidChange()
        sceneRuntime.onRuntimeFailure = { [weak self] error in
            guard let self else { return }
            let failedProjectID = self.appliedProjectID ?? self.applyLifecycle.projectID
            self.invalidateSystemIntegrationUpdate()
            try? self.screenSaverHandoff.clear()
            self.policyMonitor.stop()
            self.appliedProjectID = nil
            self.settings.lastAppliedProjectID = nil
            self.settings.lastAppliedDirectoryPath = nil
            if let failedProjectID {
                self.applyLifecycle = .failed(
                    projectID: failedProjectID,
                    message: error.localizedDescription
                )
            } else {
                self.applyLifecycle = .idle
            }
            self.notice = UserNotice(
                message: "The Scene wallpaper stopped: \(error.localizedDescription)",
                style: .error
            )
        }
        systemReduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.systemReduceMotionEnabled =
                    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                self.motionSettingsDidChange()
            }
        }
        if startsAutomatically {
            scheduleStartupWallpaperRestore()
            refresh()
            startRefreshLoop()
        }
    }

    func project(withID id: String) -> WallpaperProject? {
        // Observe catalog changes even for a currently missing collection item.
        let catalog = projects
        guard let index = projectIndexByID[id] else { return nil }
        let project = catalog[index]
        return isContentVisible(project) ? project : nil
    }

    var selectedProject: WallpaperProject? {
        guard let selectedProjectID else { return nil }
        if let selectedVisibleProjectIndex {
            return visibleProjects[selectedVisibleProjectIndex]
        }
        // Playlist trays remain an intentional selection surface even when a
        // project is absent from the current grid because it is hidden or
        // excluded by a search/filter.
        return project(withID: selectedProjectID)
    }

    // The grid already validates Return for the current selection. Share that
    // check with the inspector so both are correct on the first frame and a
    // split-view remount or animation never repeats file probes. Applying still
    // validates the actual files independently.
    @ObservationIgnored private var selectedApplyAvailability: (id: String, revision: UInt64, allowed: Bool)?

    var selectedProjectCanApply: Bool {
        guard let project = selectedProject else { return false }
        let revision = libraryContentGeneration
        if let cached = selectedApplyAvailability, cached.id == project.id, cached.revision == revision {
            return cached.allowed
        }
        let allowed = project.canApply
        selectedApplyAvailability = (project.id, revision, allowed)
        return allowed
    }

    var selectedProjects: [WallpaperProject] {
        visibleProjects.filter { selectedProjectIDs.contains($0.id) }
    }

    var selectedVisibleProjectIndex: Int? {
        guard let selectedProjectID else { return nil }
        return visibleProjectIndexByID[selectedProjectID]
    }

    var canSelectPreviousVisibleProject: Bool {
        guard let selectedVisibleProjectIndex else { return false }
        return selectedVisibleProjectIndex > visibleProjects.startIndex
    }

    var canSelectNextVisibleProject: Bool {
        guard let selectedVisibleProjectIndex else { return false }
        return selectedVisibleProjectIndex < visibleProjects.index(before: visibleProjects.endIndex)
    }

    var selectedProjectPositionTitle: String {
        guard let selectedVisibleProjectIndex else {
            return visibleProjects.isEmpty ? "0 of 0" : "— of \(visibleProjects.count)"
        }
        return "\(selectedVisibleProjectIndex + 1) of \(visibleProjects.count)"
    }

    var isApplyingScene: Bool {
        applyingSceneProjectID != nil
    }

    func configureTitleTranslation(_ configuration: WallpaperTitleIndex.Configuration?) {
        guard configuration != titleIndex.configuration else { return }
        updateTitleIndex(configuration)
    }

    private func updateTitleIndex(_ configuration: WallpaperTitleIndex.Configuration?) {
        let titles = configuration == nil ? [] : projects.compactMap { $0.translatesTitle && isContentVisible($0) ? $0.title : nil }
        titleIndex.update(titles: titles, configuration: configuration, cache: .library,
                          translate: WallpaperTranslationRequest.onDevice) { [weak self] in
            guard let self, !self.searchText.isEmpty ||
                (self.libraryQuery.sortField == .title && (!self.titleIndex.isIndexing || self.titleIndex.checked == 0))
            else { return }
            self.rebuildVisibleProjects()
        }
    }

    private func rebuildVisibleProjects() {
        let searchQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedPlaylistProjectIDs = selectedLibraryPlaylistID
            .flatMap { selectedID in
                playlistSnapshot.playlists.first { $0.id == selectedID }
            }
            .map { Set($0.items.map(\.wallpaperID)) }
        let filtered = projects.filter { project in
            guard isContentVisible(project) else { return false }
            let matchesFilter: Bool
            if let selectedPlaylistProjectIDs {
                matchesFilter = selectedPlaylistProjectIDs.contains(project.id)
                    && !self.isHidden(project)
            } else {
                matchesFilter = projectMatchesLibraryFilter(project, filter: libraryFilter)
            }
            guard matchesFilter else { return false }
            return titleIndex.matches(project, query: searchQuery)
                || (project.description?.localizedCaseInsensitiveContains(searchQuery) ?? false)
                || (project.workshopID?.contains(searchQuery) ?? false)
                || project.tags.contains {
                    $0.localizedCaseInsensitiveContains(searchQuery)
                }
        }
        let updatedProjects = libraryQuery.apply(
            to: filtered,
            translatedTitles: titleIndex.isIndexing ? [:] : titleIndex.translations,
            favoriteProjectIDs: favoriteProjectIDs,
            metadataByProjectID: projectMetadataByID
        )
        guard updatedProjects != visibleProjects else { return }
        visibleProjects = updatedProjects
        visibleProjectsGeneration &+= 1
        visibleProjectIDs = updatedProjects.map(\.id)
        visibleProjectIndexByID = Dictionary(
            uniqueKeysWithValues: visibleProjectIDs.enumerated().map { ($0.element, $0.offset) }
        )
        reconcileSelection(selectsFirstWhenEmpty: !updatedProjects.isEmpty)
    }

    private func rebuildLibraryFilterCounts() {
        var counts = Dictionary(
            uniqueKeysWithValues: LibraryFilter.allCases.map { ($0, 0) }
        )
        for project in projects {
            guard isContentVisible(project) else { continue }
            if isHidden(project) {
                counts[.hidden, default: 0] += 1
                continue
            }

            counts[.all, default: 0] += 1
            if isFavorite(project) {
                counts[.favorites, default: 0] += 1
            }
            switch project.kind {
            case .scene:
                counts[.scene, default: 0] += 1
            case .web:
                counts[.web, default: 0] += 1
            case .video:
                counts[.video, default: 0] += 1
            case .image:
                counts[.image, default: 0] += 1
            case .application, .unknown:
                break
            }
        }
        guard counts != libraryFilterCounts else { return }
        libraryFilterCounts = counts
    }

    private func rebuildAvailableLibraryFacets() {
        let unhiddenProjects = projects.filter {
            self.isContentVisible($0) && !self.isHidden($0)
        }
        availableContentRatings = Array(Set(unhiddenProjects.map(\.contentRating)))
            .sorted { $0.title < $1.title }
        var displayByKey: [String: String] = [:]
        for tag in unhiddenProjects.flatMap(\.tags) {
            let key = tag.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            displayByKey[key, default: tag] = displayByKey[key] ?? tag
        }
        availableTags = displayByKey.values.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    var activeLibraryFacetCount: Int {
        libraryQuery.selectedKinds.count
            + libraryQuery.excludedKinds.count
            + libraryQuery.selectedContentRatings.count
            + libraryQuery.excludedContentRatings.count
            + libraryQuery.selectedAspectGroups.count
            + libraryQuery.excludedAspectGroups.count
            + libraryQuery.selectedResolutionClasses.count
            + libraryQuery.excludedResolutionClasses.count
            + libraryQuery.selectedSources.count
            + libraryQuery.excludedSources.count
            + libraryQuery.selectedTags.count
            + libraryQuery.excludedTags.count
            + libraryQuery.selectedFeatureTags.count
            + libraryQuery.excludedFeatureTags.count
            + (libraryQuery.favoritesOnly ? 1 : 0)
            + (libraryQuery.excludeFavorites ? 1 : 0)
            + (libraryQuery.customizableOnly ? 1 : 0)
            + (libraryQuery.excludeCustomizable ? 1 : 0)
            + (libraryQuery.audioResponsiveOnly ? 1 : 0)
            + (libraryQuery.excludeAudioResponsive ? 1 : 0)
            + (libraryQuery.dateAddedRange == nil ? 0 : 1)
    }

    func clearLibraryFacets() {
        var updatedQuery = libraryQuery
        updatedQuery.selectedKinds.removeAll()
        updatedQuery.excludedKinds.removeAll()
        updatedQuery.selectedContentRatings.removeAll()
        updatedQuery.excludedContentRatings.removeAll()
        updatedQuery.selectedAspectGroups.removeAll()
        updatedQuery.excludedAspectGroups.removeAll()
        updatedQuery.selectedResolutionClasses.removeAll()
        updatedQuery.excludedResolutionClasses.removeAll()
        updatedQuery.selectedSources.removeAll()
        updatedQuery.excludedSources.removeAll()
        updatedQuery.selectedTags.removeAll()
        updatedQuery.excludedTags.removeAll()
        updatedQuery.selectedFeatureTags.removeAll()
        updatedQuery.excludedFeatureTags.removeAll()
        updatedQuery.favoritesOnly = false
        updatedQuery.excludeFavorites = false
        updatedQuery.customizableOnly = false
        updatedQuery.excludeCustomizable = false
        updatedQuery.audioResponsiveOnly = false
        updatedQuery.excludeAudioResponsive = false
        updatedQuery.dateAddedRange = nil
        libraryQuery = updatedQuery
    }

    var favoriteCount: Int {
        projectCount(for: .favorites)
    }

    func isFavorite(_ project: WallpaperProject) -> Bool {
        favoriteProjectIDs.contains(project.id)
    }

    var hiddenProjectCount: Int {
        projectCount(for: .hidden)
    }

    var unhiddenProjectCount: Int {
        projectCount(for: .all)
    }

    /// Number of available wallpapers in the selected sidebar source before
    /// search text and refinement facets narrow the visible result set.
    var selectedLibrarySourceProjectCount: Int {
        if let selectedLibraryPlaylistID {
            guard let playlist = playlistSnapshot.playlists.first(where: {
                $0.id == selectedLibraryPlaylistID
            }) else { return 0 }
            let projectIDs = Set(playlist.items.map(\.wallpaperID))
            return projects.count { project in
                projectIDs.contains(project.id)
                    && self.isContentVisible(project)
                    && !self.isHidden(project)
            }
        }
        return projectCount(for: libraryFilter)
    }

    func projectCount(for filter: LibraryFilter) -> Int {
        libraryFilterCounts[filter] ?? 0
    }

    private func projectMatchesLibraryFilter(
        _ project: WallpaperProject,
        filter: LibraryFilter
    ) -> Bool {
        switch filter {
        case .all:
            !isHidden(project)
        case .favorites:
            !isHidden(project) && isFavorite(project)
        case .scene:
            !isHidden(project) && project.kind == .scene
        case .web:
            !isHidden(project) && project.kind == .web
        case .video:
            !isHidden(project) && project.kind == .video
        case .image:
            !isHidden(project) && project.kind == .image
        case .hidden:
            isHidden(project)
        }
    }

    func isContentVisible(_ project: WallpaperProject) -> Bool {
        settings.showsMatureContent
            || !project.contentRating.isRestrictedMatureContent
    }

    func setFavorite(_ isFavorite: Bool, for project: WallpaperProject) {
        setFavorite(isFavorite, for: [project.id])
    }

    func setFavorite(_ isFavorite: Bool, for projectIDs: [String]) {
        let normalizedIDs = Set(projectIDs.filter { !$0.isEmpty })
        guard !normalizedIDs.isEmpty else { return }

        var updatedIDs = favoriteProjectIDs
        if isFavorite {
            updatedIDs.formUnion(normalizedIDs)
        } else {
            updatedIDs.subtract(normalizedIDs)
        }
        guard updatedIDs != favoriteProjectIDs else { return }

        do {
            try favoritesPersistence.save(updatedIDs)
            favoriteProjectIDs = updatedIDs
            rebuildLibraryFilterCounts()
            if libraryFilter == .favorites
                || (libraryFilter != .hidden
                    && (libraryQuery.favoritesOnly || libraryQuery.excludeFavorites)) {
                rebuildVisibleProjects()
            }
        } catch {
            notice = UserNotice(
                message: "The favorite could not be saved: \(error.localizedDescription)",
                style: .error
            )
        }
    }

    func toggleFavorite(_ project: WallpaperProject) {
        setFavorite(!isFavorite(project), for: project)
    }

    func isHidden(_ project: WallpaperProject) -> Bool {
        hiddenProjectIDs.contains(project.id)
    }

    func setHidden(_ isHidden: Bool, for project: WallpaperProject) {
        setHidden(isHidden, for: [project.id])
    }

    func setHidden(_ isHidden: Bool, for projectIDs: [String]) {
        let normalizedIDs = Set(projectIDs.filter { !$0.isEmpty })
        guard !normalizedIDs.isEmpty else { return }

        var updatedIDs = hiddenProjectIDs
        if isHidden {
            updatedIDs.formUnion(normalizedIDs)
        } else {
            updatedIDs.subtract(normalizedIDs)
        }
        guard updatedIDs != hiddenProjectIDs else { return }

        do {
            try hiddenPersistence.save(updatedIDs)
            hiddenProjectIDs = updatedIDs
            rebuildLibraryFilterCounts()
            rebuildAvailableLibraryFacets()
            rebuildVisibleProjects()
            let count = normalizedIDs.count
            notice = UserNotice(
                message: hiddenNoticeMessage(isHidden: isHidden, count: count),
                style: .success
            )
        } catch {
            notice = UserNotice(
                message: "Hidden wallpapers could not be saved: \(error.localizedDescription)",
                style: .error
            )
        }
    }

    func toggleHidden(_ project: WallpaperProject) {
        setHidden(!isHidden(project), for: project)
    }

    func metadata(for project: WallpaperProject) -> LibraryProjectMetadata {
        projectMetadataByID[project.id]
            ?? LibraryProjectMetadata(
                source: project.sourceHint
                    ?? (project.workshopID == nil ? .local : .workshop)
            )
    }

    private func hiddenNoticeMessage(isHidden: Bool, count: Int) -> String {
        if isHidden {
            if count == 1 {
                return "Wallpaper hidden. Select Hidden in the sidebar to restore it."
            }
            return "\(count) wallpapers hidden. Select Hidden in the sidebar to restore them."
        }
        if count == 1 {
            return "Wallpaper restored to the library."
        }
        return "\(count) wallpapers restored to the library."
    }

    var isManuallyPaused: Bool {
        policyMonitor.state.isManuallyPaused
    }

    var displayWindowCoverages: [DisplayWindowCoverage] {
        policyMonitor.state.displayWindowCoverages
    }

    var playbackDecision: PlaybackPolicyDecision { policyMonitor.decision }
    var thermalRenderingLevel: ThermalRenderBudget.Level { policyMonitor.state.thermalLevel }

    var statusTitle: String {
        if isApplyingScene { return "Starting scene…" }
        if appliedProjectID != nil, policyMonitor.decision.action == .mute {
            return "Muted — \(policyReasonTitle)"
        }
        if appliedProjectID != nil, policyMonitor.decision.action == .pause {
            return "Paused — \(policyReasonTitle)"
        }
        if appliedProjectID != nil, policyMonitor.decision.action == .stopAndRelease {
            return "Suspended — \(policyReasonTitle)"
        }
        if let active = projects.first(where: { $0.id == appliedProjectID }) {
            return "Active: \(active.title)"
        }
        return "No live wallpaper"
    }

    var statusSystemImage: String {
        if isApplyingScene { return "hourglass" }
        if notice?.style == .error { return "exclamationmark.triangle.fill" }
        if appliedProjectID != nil, policyMonitor.decision.action == .mute {
            return "speaker.slash.circle.fill"
        }
        if appliedProjectID != nil, policyMonitor.decision.action == .pause {
            return "pause.circle.fill"
        }
        if appliedProjectID != nil, policyMonitor.decision.action == .stopAndRelease {
            return "stop.circle.fill"
        }
        if appliedProjectID != nil { return "sparkles.rectangle.stack.fill" }
        return "sparkles.rectangle.stack"
    }

    private var policyReasonTitle: String {
        switch policyMonitor.decision.reason {
        case .manualPause: "Manual pause"
        case .visibleApplication: "Another app is visible"
        case .fullscreenApplication: "Fullscreen app"
        case .applicationAudio: "Another app is playing audio"
        case .batteryPower: "Battery power"
        case .lowBattery: "Low battery"
        case .lowPowerMode: "Low Power Mode"
        case .applicationRule:
            if let bundleIdentifier = policyMonitor.decision.applicationRuleDecision?.bundleIdentifier {
                "Rule for \(bundleIdentifier)"
            } else {
                "Application rule"
            }
        case .systemSleep: "System sleep"
        case .displaySleep: "Display sleep"
        case .inactiveUserSession: "Inactive user session"
        case .normalPlayback: "Playback policy"
        }
    }

    var scenePropertiesUpdateLive: Bool {
        sceneRuntime.supportsLiveUserProperties
    }

    /// Runtime discovery crosses Steam library metadata and several candidate
    /// app/assets paths. Keep that filesystem work off MainActor and publish a
    /// small cached snapshot for the inspector and Settings UI.
    func refreshSceneRuntimeAvailability() {
        let request = SceneRuntimeAvailabilityRequest(
            runtimePath: settings.sceneRuntimeApplicationPath,
            assetsPath: settings.sceneAssetsDirectoryPath,
            customLibraryRoots: settings.customLibraryRoots
        )
        if sceneRuntimeAvailabilityRequest == request,
           sceneRuntimeAvailabilityTask != nil {
            return
        }

        let inputsChanged = sceneRuntimeAvailabilityRequest != request
        sceneRuntimeAvailabilityTask?.cancel()
        sceneRuntimeAvailabilityRequest = request
        sceneRuntimeAvailabilityGeneration = UUID()
        let generation = sceneRuntimeAvailabilityGeneration
        if inputsChanged {
            isSceneRuntimeAvailabilityResolved = false
        }
        sceneRuntimeAvailabilityTask = Task { [weak self] in
            let availability = await Task.detached(priority: .utility) {
                SceneRuntimeLocator().availability(
                    runtimePath: request.runtimePath,
                    assetsPath: request.assetsPath,
                    customLibraryRoots: request.customLibraryRoots
                )
            }.value
            guard !Task.isCancelled,
                  let self,
                  self.sceneRuntimeAvailabilityGeneration == generation else { return }
            if self.sceneRuntimeAvailability != availability {
                self.sceneRuntimeAvailability = availability
            }
            if !self.isSceneRuntimeAvailabilityResolved {
                self.isSceneRuntimeAvailabilityResolved = true
            }
            self.sceneRuntimeAvailabilityTask = nil
        }
    }

    var screenSaverInstalled: Bool {
        FileManager.default.fileExists(atPath: Self.installedScreenSaverURL.path)
    }

    var screenSaverSelected: Bool {
        KeiraScreenSaverSelection.isSelected(Self.installedScreenSaverURL)
    }

    var screenSaverSetupComplete: Bool {
        screenSaverInstalled && screenSaverSelected
    }

    var nativeLockScreenExtensionAvailable: Bool {
        NativeWallpaperExtensionPublisher.isBundledAndSupported
    }

    var nativeLockScreenSetupComplete: Bool {
        NativeWallpaperExtensionPublisher.isReady
    }

    var nativeLockScreenProviderIsActive: Bool {
        NativeWallpaperExtensionPublisher.isDesktopReady
    }

    func refresh(showNotice: Bool = false) {
        refreshSceneRuntimeAvailability()
        guard !isRefreshing else { return }
        isRefreshing = true
        var resolvedCustomRoots = settings.customLibraryRoots
        if discoverInstalledLibraries {
            let storagePaths = KeiraFileSystemPaths.current
            for managedRoot in [storagePaths.importedWallpapersRoot, storagePaths.workshopRoot]
            where FileManager.default.fileExists(atPath: managedRoot.path) {
                let normalizedRoot = managedRoot.standardizedFileURL.resolvingSymlinksInPath()
                if !resolvedCustomRoots.contains(where: { $0.path == normalizedRoot.path }) {
                    resolvedCustomRoots.append(normalizedRoot)
                }
            }
        }
        let customRoots = resolvedCustomRoots
        let locator = discoverInstalledLibraries ? locator : nil
        let scanner = scanner
        let macOSWallpaperDiscoverer = macOSWallpaperDiscoverer
        let metadataResolver = metadataResolver
        let bundledProjectDirectory = discoverInstalledLibraries ? BundledResources.demoWallpaperDirectory : nil
        let includesMacOSWallpapers = settings.includesMacOSWallpapers
        let refreshStartedAt = ContinuousClock.now
        let currentProjects = projects
        let currentMetadataByProjectID = projectMetadataByID
        let currentPreviewFingerprintsByProjectID = previewFingerprintsByProjectID

        refreshTask = Task {
            let discovery = await Task.detached(priority: .utility) {
                let workshopDirectories = locator?.discoverWorkshopContentDirectories(customRoots: customRoots) ?? []
                var result = scanner.scan(
                    workshopContentDirectories: workshopDirectories,
                    customRoots: customRoots,
                    bundledProjectDirectory: bundledProjectDirectory
                )
                if includesMacOSWallpapers {
                    var projectsByID = Dictionary(
                        uniqueKeysWithValues: result.projects.map { ($0.id, $0) }
                    )
                    for project in macOSWallpaperDiscoverer() {
                        projectsByID[project.id] = project
                    }
                    let projects = projectsByID.values.sorted {
                        let titleOrder = $0.title.localizedStandardCompare($1.title)
                        return titleOrder == .orderedSame
                            ? $0.id < $1.id
                            : titleOrder == .orderedAscending
                    }
                    result = LibraryScanResult(projects: projects, warnings: result.warnings)
                }
                var steamItemStates: [String: SteamWorkshopItemState] = [:]
                for contentDirectory in workshopDirectories {
                    let manifestURL = contentDirectory
                        .deletingLastPathComponent()
                        .deletingLastPathComponent()
                        .appendingPathComponent(
                            "appworkshop_\(SteamLibraryLocator.wallpaperEngineAppID).acf",
                            isDirectory: false
                        )
                    guard let state = try? SteamWorkshopStateReader().read(manifestURL: manifestURL) else {
                        continue
                    }
                    steamItemStates.merge(state.itemStates) { current, _ in current }
                }
                for subscriptionURL in locator?.discoverWorkshopSubscriptionFileURLs() ?? [] {
                    guard let state = try? SteamWorkshopSubscriptionStateReader().read(
                        subscriptionURL: subscriptionURL
                    ) else { continue }
                    for (itemID, subscribedAt) in state.subscribedAtByItemID {
                        if let itemState = steamItemStates[itemID] {
                            // Ledgers are ordered newest-account-state first;
                            // preserve the first subscription timestamp found.
                            if itemState.subscribedAt == nil {
                                steamItemStates[itemID] = itemState.withSubscribedAt(subscribedAt)
                            }
                        } else {
                            steamItemStates[itemID] = SteamWorkshopItemState(
                                updatedAt: nil,
                                touchedAt: nil,
                                subscribedAt: subscribedAt
                            )
                        }
                    }
                }
                return (result, steamItemStates)
            }.value
            let result = discovery.0
            let steamItemStates = discovery.1

            let resolvedRefresh = await Task.detached(priority: .utility) {
                var metadataByID: [String: LibraryProjectMetadata] = [:]
                var previewFingerprintsByID: [String: LibraryPreviewFingerprint] = [:]
                let projectsChanged = result.projects != currentProjects
                var defaultPropertyValuesByID: [String: [String: JSONValue]] = [:]
                for project in result.projects {
                    metadataByID[project.id] = await metadataResolver.resolve(
                        project: project,
                        bundledProjectDirectory: bundledProjectDirectory,
                        steamItemState: project.workshopID.flatMap { steamItemStates[$0] }
                    )
                    previewFingerprintsByID[project.id] = Self.previewFingerprint(for: project)
                    if projectsChanged {
                        defaultPropertyValuesByID[project.id] = Self.defaultPropertyValues(for: project)
                    }
                }
                metadataResolver.retainProjects(result.projects)
                return ResolvedLibraryRefresh(
                    metadataByProjectID: metadataByID,
                    previewFingerprintsByProjectID: previewFingerprintsByID,
                    defaultPropertyValuesByProjectID: defaultPropertyValuesByID,
                    updatedProjectIndex: !projectsChanged ? nil : Dictionary(
                        result.projects.enumerated().map { ($0.element.id, $0.offset) },
                        uniquingKeysWith: { first, _ in first }
                    ),
                    metadataChanged: metadataByID != currentMetadataByProjectID,
                    previewFingerprintsChanged:
                        previewFingerprintsByID != currentPreviewFingerprintsByProjectID
                )
            }.value

            if let updatedIndex = resolvedRefresh.updatedProjectIndex {
                let previousIndex = projectIndexByID
                preparation.invalidate()
                preparationWorker?.cancel()
                projects = result.projects
                projectIndexByID = updatedIndex
                if !previousIndex.isEmpty {
                    for project in projects.lazy.filter({
                        $0.kind == .scene && previousIndex[$0.id] == nil && !WallpaperArchive.isManagedCopy($0)
                    }).prefix(4) {
                        scheduleScenePreparation(project, priority: false)
                    }
                }
                updateTitleIndex(titleIndex.configuration)
                rebuildLibraryFilterCounts()
                rebuildAvailableLibraryFacets()
            }
            if resolvedRefresh.metadataChanged {
                projectMetadataByID = resolvedRefresh.metadataByProjectID
            }
            if resolvedRefresh.previewFingerprintsChanged {
                previewFingerprintsByProjectID = resolvedRefresh.previewFingerprintsByProjectID
            }
            if resolvedRefresh.projectsChanged || resolvedRefresh.previewFingerprintsChanged {
                libraryContentGeneration &+= 1
            }
            if resolvedRefresh.projectsChanged || resolvedRefresh.metadataChanged {
                rebuildVisibleProjects()
            }
            if resolvedRefresh.projectsChanged {
                reconcileProperties(for: projects, defaults: resolvedRefresh.defaultPropertyValuesByProjectID)
            }
            seedDefaultMacOSPlaylistsIfNeeded(from: result.projects)
            reconcileStartupSelectionWithLibraryIfNeeded()
            Self.logger.info(
                "Library refresh completed in \(refreshStartedAt.duration(to: .now).description, privacy: .public); projects=\(result.projects.count) warnings=\(result.warnings.count)"
            )
            isRefreshing = false

            if showNotice {
                notice = UserNotice(
                    message: result.warnings.isEmpty
                        ? "Library is up to date."
                        : "Library refreshed with \(result.warnings.count) warning(s).",
                    style: result.warnings.isEmpty ? .success : .warning
                )
            }
            if playlistSnapshot.activePlaylistID != nil {
                resumeActivePlaylistIfNeeded()
            } else {
                restoreWallpaperIfNeeded()
            }
        }
    }

    /// Awaitable entry point used by the grid's native pull-to-refresh gesture.
    func refreshAndWait(showNotice: Bool = false) async {
        if !isRefreshing {
            refresh(showNotice: showNotice)
        }
        let task = refreshTask
        await task?.value
    }

    func addLibraryFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Wallpaper Engine library"
        panel.message = "Select a 431960 Workshop folder, a Steam library, or one wallpaper project."
        panel.prompt = "Add Library"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.addLibraryRoot(url)
        refresh(showNotice: true)
    }

    func sharingItem(for project: WallpaperProject) -> WallpaperShareItem {
        WallpaperShareItem(project: project, values: propertyOverrides[project.id] ?? [:],
                           presentation: presentationValues[project.id], presets: presets(for: project))
    }

    // Install into the fresh identity without going through the live property,
    // selection or presentation actions. A subsequent scan merges the defaults.
    func restoreSharedSettings(_ installed: WallpaperArchive.Installed) throws {
        guard let settings = installed.settings else { return }
        let project = installed.project
        let values = settings.current.applyingProperties(to: project.properties, currentOverrides: [:])
        if !values.isEmpty {
            propertyOverrides[project.id] = values
            schedulePropertyPersistence()
        }
        var presentation = settings.current.presentation
        presentation.normalize()
        presentationValues[project.id] = presentation
        schedulePresentationPersistence()
        if !settings.presets.isEmpty, !saveWallpaperPresets(settings.presets, for: project) {
            throw SharingFailure("The project was imported but Keira couldn't save its presets.")
        }
    }

    func importWallpaperProjects() {
        let panel = NSOpenPanel()
        panel.title = "Import Wallpapers"
        panel.message = "Select a Keira wallpaper, project ZIP, wallpaper folder, project.json, or a WebM, MKV, WMV, MP4, MOV or M4V file."
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.allowedContentTypes = [.json, .zip, WallpaperSharing.type] + LocalVideoImport.contentTypes

        guard panel.runModal() == .OK else { return }
        importSelectedWallpapers(panel.urls)
    }

    func removeLibraryFolder(_ url: URL) {
        settings.removeLibraryRoot(url)
        refresh()
    }

    func applySelectedWallpaper() {
        guard let selectedProject else { return }
        applyManually(project: selectedProject, remember: true)
    }

    // Snapshot the filtered IDs without triggering apply-on-selection.
    func changeLibrarySelection(_ command: LibrarySelectionCommand) {
        let result = LibrarySelectionReducer.bulkSelection(
            command, orderedIDs: visibleProjectIDs, primaryID: selectedProjectID
        )
        selectedProjectIDs = result.selectedIDs
        selectedProjectID = result.primaryID
        selectionAnchorProjectID = result.anchorID
    }

    func select(project: WallpaperProject) {
        select(project: project, modifiers: [])
    }

    /// Selects a project from a playlist without requiring it to be present in
    /// the filtered library grid. Hidden and filtered projects still drive the
    /// inspector, while grid keyboard navigation remains limited to visible
    /// projects through `selectedVisibleProjectIndex`.
    func selectFromPlaylist(project: WallpaperProject) {
        selectedProjectIDs = [project.id]
        selectedProjectID = project.id
        selectionAnchorProjectID = project.id

        applySelectedProjectIfConfigured(project)
    }

    func select(
        project: WallpaperProject,
        modifiers: LibrarySelectionModifiers
    ) {
        guard visibleProjectIndexByID[project.id] != nil else { return }
        if modifiers.isEmpty {
            selectedProjectIDs = [project.id]
            selectedProjectID = project.id
            selectionAnchorProjectID = project.id
            applySelectedProjectIfConfigured(project)
            return
        }

        let current = LibrarySelectionResult(
            selectedIDs: selectedProjectIDs,
            primaryID: selectedProjectID,
            anchorID: selectionAnchorProjectID
        )
        let result = LibrarySelectionReducer.select(
            project.id,
            orderedIDs: visibleProjectIDs,
            current: current,
            modifiers: modifiers
        )
        selectedProjectIDs = result.selectedIDs
        selectedProjectID = result.primaryID
        selectionAnchorProjectID = result.anchorID
    }

    // Discover and Library share the same Instant Apply policy while
    // retaining their independent selections.
    func applySelectedProjectIfConfigured(_ project: WallpaperProject) {
        guard settings.appliesWallpaperOnSelection else {
            scheduleScenePreparation(project)
            return
        }
        workshopAcquisition.cancelInstantApply()
        guard !isAppliedOrLoading(project), isContentVisible(project), project.canApply else { return }
        if !isApplyingPlaylistSelection { deactivatePlaylistForManualApply() }
        // Nothing has touched the current renderer yet. Returning to it
        // during preflight should leave its playback clock and window alone.
        if project.id == appliedProjectID, pendingScene != nil, canWithdrawSceneSelection {
            sceneApplyGeneration = UUID()
            sceneHandoff.cancel()
            pendingScene = nil
            applyLifecycle = .active(projectID: project.id)
            notice = nil
            startPreparationWorker()
            return
        }
        // Once issued, a live switch can reach the desktop even if a newer
        // selection supersedes it. Keep quick browsing in cancellable preflight.
        let settleUntil = appliedProjectID != nil && !isApplyingPlaylistSelection
            ? ContinuousClock.now + .milliseconds(250) : nil
        applyValidatedProject(project, remember: true, sceneStart: settleUntil)
    }

    private func isAppliedOrLoading(_ project: WallpaperProject) -> Bool {
        // The outgoing wallpaper stays active until the replacement is ready.
        // Only the latest target can suppress a selection during that interval.
        if let applyingSceneProjectID { return applyingSceneProjectID == project.id }
        if applyLifecycle.isLoading { return applyLifecycle.projectID == project.id }
        return appliedProjectID == project.id
    }

    func applyFromLibraryDoubleClick(_ project: WallpaperProject) {
        if selectedProjectID != project.id || selectedProjectIDs.count != 1 {
            select(project: project, modifiers: [])
        }
        guard !settings.appliesWallpaperOnSelection || !isAppliedOrLoading(project) else { return }
        applyManually(project: project, remember: true)
    }

    func applyFromPlaylistDoubleClick(_ project: WallpaperProject) {
        if selectedProjectID != project.id || selectedProjectIDs.count != 1 {
            selectFromPlaylist(project: project)
        }
        guard !settings.appliesWallpaperOnSelection || !isAppliedOrLoading(project) else { return }
        applyManually(project: project, remember: true)
    }

    func isSelected(_ project: WallpaperProject) -> Bool {
        selectedProjectIDs.contains(project.id)
    }

    func selectedProjectIDs(including project: WallpaperProject) -> [String] {
        if selectedProjectIDs.contains(project.id) {
            return visibleProjects.compactMap { selectedProjectIDs.contains($0.id) ? $0.id : nil }
        }
        return [project.id]
    }

    func ensureVisibleProjectIsSelected() {
        guard selectedProject == nil else { return }
        reconcileSelection(selectsFirstWhenEmpty: true)
    }

    func selectPreviousVisibleProject() {
        selectVisibleProject(offset: -1)
    }

    func selectNextVisibleProject() {
        selectVisibleProject(offset: 1)
    }

    private func selectVisibleProject(offset: Int) {
        guard
            let selectedVisibleProjectIndex,
            let destinationIndex = visibleProjects.index(
                selectedVisibleProjectIndex,
                offsetBy: offset,
                limitedBy: offset < 0 ? visibleProjects.startIndex : visibleProjects.index(before: visibleProjects.endIndex)
            ),
            destinationIndex != selectedVisibleProjectIndex
        else { return }
        select(project: visibleProjects[destinationIndex])
    }

    private func reconcileSelection(selectsFirstWhenEmpty: Bool) {
        if removedWorkshopSelection != nil {
            selectedProjectIDs.formIntersection(visibleProjectIDs)
            selectionAnchorProjectID = nil
            return
        }
        let result = LibrarySelectionReducer.reconcile(
            LibrarySelectionResult(
                selectedIDs: selectedProjectIDs,
                primaryID: selectedProjectID,
                anchorID: selectionAnchorProjectID
            ),
            orderedIDs: visibleProjectIDs,
            selectsFirstWhenEmpty: selectsFirstWhenEmpty
        )
        selectedProjectIDs = result.selectedIDs
        selectedProjectID = result.primaryID
        selectionAnchorProjectID = result.anchorID
    }

    func apply(project: WallpaperProject, remember: Bool) {
        guard isContentVisible(project) else {
            let message = "Turn off Hide mature content in Settings → General to use this wallpaper."
            applyLifecycle = .failed(projectID: project.id, message: message)
            notice = UserNotice(message: message, style: .warning)
            return
        }
        guard project.canApply else {
            applyLifecycle = .failed(
                projectID: project.id,
                message: project.compatibilitySummary
            )
            notice = UserNotice(message: project.compatibilitySummary, style: .warning)
            return
        }

        applyValidatedProject(project, remember: remember)
    }

    private func applyValidatedProject(
        _ project: WallpaperProject, remember: Bool, sceneStart: ContinuousClock.Instant? = nil
    ) {
        workshopAcquisition.cancelInstantApply()
        if remember {
            // Neither the bootstrap parser nor a late full scan may restore an
            // earlier selection once the user has chosen a wallpaper.
            startupRestoreTask?.cancel()
            hasAttemptedRestore = true
            needsStartupSelectionReconciliation = false
        }
        if project.id != appliedProjectID { policyMonitor.setForcePlay(false) }
        if project.kind == .scene {
            cancelAppleMediaApply()
            if remember, let issued = sceneHandoff.reselectIssued(project, remember: remember) {
                beginSceneRequest(issued)
                return
            }
            startSceneApply(project: project, remember: remember, notBefore: sceneStart)
            return
        }

        if project.kind == .image,
           let entryURL = project.entryURL,
           AppleDesktopPictureSourcePolicy.allows(entryURL) {
            startAppleDesktopPictureApply(project: project, remember: remember)
            return
        }

        if project.kind == .video,
           let sourceURL = project.entryURL,
           !sourceURL.isFileURL,
           AppleAerialVideoSourcePolicy.allows(sourceURL) {
            startAppleAerialApply(project: project, remember: remember)
            return
        }

        cancelAppleMediaApply()
        applyPreparedProject(project, remember: remember)
    }

    func renderMobileRendition(
        for project: WallpaperProject
    ) async throws -> NativeCompanionMobileRendition {
        let sceneConfiguration = mobileSceneRenditionConfiguration(for: project)
        return try await mobileRenditionRenderer.renderStill(
            project: project,
            presentation: presentation(for: project),
            userProperties: propertyValues[project.id] ?? [:],
            sceneConfiguration: sceneConfiguration
        )
    }

    func renderMobileCropPreview(for project: WallpaperProject) async throws -> Data {
        try await mobileRenditionRenderer.renderFullResolutionPreview(
            project: project,
            presentation: presentation(for: project),
            userProperties: propertyValues[project.id] ?? [:],
            sceneConfiguration: mobileSceneRenditionConfiguration(for: project)
        )
    }

    private func mobileSceneRenditionConfiguration(
        for project: WallpaperProject
    ) -> SceneMobileRenditionConfiguration? {
        guard project.kind == .scene else { return nil }
        return SceneMobileRenditionConfiguration(
            runtimePath: settings.sceneRuntimeApplicationPath,
            assetsPath: settings.sceneAssetsDirectoryPath,
            customLibraryRoots: settings.customLibraryRoots,
            frameRate: settings.frameRate.framesPerSecond,
            quality: settings.quality,
            sceneQualityOptions: settings.sceneQualityOptions,
            allowsSceneScripts: settings.allowsSceneScripts
        )
    }

    private func applyPreparedProject(_ project: WallpaperProject, remember: Bool) {

        if project.kind == .video,
           let sourceURL = project.entryURL,
           !sourceURL.isFileURL,
           AppleAerialVideoSourcePolicy.allows(sourceURL),
           !cacheNetworkPreferences.appleMediaNetworkMode.allowsStreaming {
            let message = "Apple media streaming is disabled in Cache & Network settings."
            applyLifecycle = .failed(projectID: project.id, message: message)
            notice = UserNotice(message: message, style: .warning)
            return
        }

        refreshPowerBeforePlayback()
        sceneApplyGeneration = UUID()
        sceneHandoff.cancel()
        scenePropertyUpdateTask?.cancel()
        invalidateSystemIntegrationUpdate()
        pendingScene = nil
        applyLifecycle = .loading(projectID: project.id)
        do {
            try desktopController.apply(
                project: project,
                scaling: presentation(for: project).scaling,
                frameRate: settings.frameRate.framesPerSecond,
                muted: presentation(for: project).audioMuted(defaultMuted: settings.muteAudio),
                renderResolutionScale: settings.renderResolutionScale,
                displayMode: settings.displayMode,
                allowsInteraction: settings.allowsInteraction,
                userProperties: propertyValues[project.id] ?? [:],
                presentation: presentation(for: project),
                allowsAudioResponse: settings.allowsWebAudioResponse,
                allowsMediaIntegration: settings.allowsWebMediaIntegration
            )
            reconcileDisplayAssignments()
            sceneRuntime.stopAndRelease()
            appliedProjectID = project.id
            monitorPictureForSystemHandoff(project, allowsStaticSync: remember)
            if remember {
                settings.lastAppliedProjectID = project.id
                settings.lastAppliedDirectoryPath = project.directoryURL.path
            }
            startMonitoringPlayback()
            notice = nil
            updateSystemIntegrations(
                for: project,
                allowsStaticDesktopSynchronization: remember
            )
        } catch {
            applyLifecycle = .failed(projectID: project.id, message: error.localizedDescription)
            notice = UserNotice(message: error.localizedDescription, style: .error)
        }
    }

    /// Reuse a verified full-quality local movie before creating the desktop
    /// player. The Lock Screen may already have downloaded this Aerial, and a
    /// paused startup must not depend on streaming to replace its tiny preview.
    private func startAppleAerialApply(project: WallpaperProject, remember: Bool) {
        guard let sourceURL = project.entryURL else { return }
        cancelAppleMediaApply()
        sceneApplyGeneration = UUID()
        sceneHandoff.cancel()
        scenePropertyUpdateTask?.cancel()
        invalidateSystemIntegrationUpdate()
        pendingScene = nil
        applyLifecycle = .loading(projectID: project.id)
        let generation = appleMediaApplyGeneration
        let cache = appleAerialMediaCache
        appleMediaApplyTask = Task { [weak self] in
            // This lookup performs no network request and creates no cache.
            // If no safe local copy exists, the existing streaming policy still
            // decides whether the original catalog URL may be played.
            let localURL = try? await cache.cachedVideoURL(for: sourceURL, projectID: project.id)
            guard !Task.isCancelled, let self,
                  self.appleMediaApplyGeneration == generation else { return }
            self.appleMediaApplyTask = nil
            let playbackProject = localURL.map { Self.replacingEntryURL(in: project, with: $0) } ?? project
            self.applyPreparedProject(playbackProject, remember: remember)
        }
    }

    private func startAppleDesktopPictureApply(project: WallpaperProject, remember: Bool) {
        guard let sourceURL = project.entryURL else { return }
        guard sourceURL.isFileURL || cacheNetworkPreferences.appleMediaNetworkMode.allowsDownloads else {
            let message = "Apple media downloads are disabled in Cache & Network settings."
            applyLifecycle = .failed(projectID: project.id, message: message)
            notice = UserNotice(message: message, style: .warning)
            return
        }
        cancelAppleMediaApply()
        sceneApplyGeneration = UUID()
        sceneHandoff.cancel()
        scenePropertyUpdateTask?.cancel()
        invalidateSystemIntegrationUpdate()
        pendingScene = nil
        applyLifecycle = .loading(projectID: project.id)
        notice = UserNotice(
            message: "Downloading the full-resolution macOS Picture…",
            style: .info
        )

        let generation = UUID()
        appleMediaApplyGeneration = generation
        let cache = appleDesktopPictureMediaCache
        appleMediaApplyTask = Task { [weak self] in
            do {
                let localURL = try await cache.localImageURL(
                    for: sourceURL,
                    projectID: project.id
                )
                try Task.checkCancellation()
                guard let self,
                      self.appleMediaApplyGeneration == generation else { return }
                self.appleMediaApplyTask = nil
                self.applyPreparedProject(
                    Self.replacingEntryURL(in: project, with: localURL),
                    remember: remember
                )
            } catch is CancellationError {
                return
            } catch {
                guard let self,
                      self.appleMediaApplyGeneration == generation else { return }
                self.appleMediaApplyTask = nil
                self.applyLifecycle = .failed(
                    projectID: project.id,
                    message: error.localizedDescription
                )
                self.notice = UserNotice(message: error.localizedDescription, style: .error)
            }
        }
    }

    private func cancelAppleMediaApply() {
        appleMediaApplyGeneration = UUID()
        appleMediaApplyTask?.cancel()
        appleMediaApplyTask = nil
    }

    func applyManually(project: WallpaperProject, remember: Bool) {
        if !isApplyingPlaylistSelection {
            deactivatePlaylistForManualApply()
        }
        apply(project: project, remember: remember)
    }

    var stoppedProject: WallpaperProject? {
        guard let stoppedProjectID, let project = project(withID: stoppedProjectID),
              project.canApply, !isHidden(project) else { return nil }
        return project
    }

    func clearWallpaper() {
        workshopAcquisition.cancelInstantApply()
        if let id = applyLifecycle.isLoading ? applyLifecycle.projectID : appliedProjectID {
            stoppedProjectID = id
        }
        preparation.invalidate()
        preparationWorker?.cancel()
        // An outstanding timer would otherwise restart playback after Stop.
        stopPlaylist(showNotice: false)
        cancelDisplayTasks()
        cancelAppleMediaApply()
        sceneApplyGeneration = UUID()
        sceneHandoff.cancel()
        scenePropertyUpdateTask?.cancel()
        invalidateSystemIntegrationUpdate()
        nativeActivationRefreshTask?.cancel()
        nativeSetupRepairTask?.cancel()
        nativeWallpaperActivationPendingProjectID = nil
        pendingScene = nil
        desktopController.stopAndRelease()
        sceneRuntime.stopAndRelease()
        try? screenSaverHandoff.clear()
        policyMonitor.setManuallyPaused(false)
        policyMonitor.stop()
        appliedProjectID = nil
        settings.lastAppliedProjectID = nil
        applyLifecycle = .idle
        settings.lastAppliedDirectoryPath = nil
        notice = UserNotice(message: "Live wallpaper stopped.", style: .info)
    }

    func setForcePlay(_ enabled: Bool) {
        guard appliedProjectID != nil else { return }
        policyMonitor.setForcePlay(enabled)
    }

    func toggleManualPause() {
        guard appliedProjectID != nil else { return }
        policyMonitor.start()
        policyMonitor.setManuallyPaused(!policyMonitor.state.isManuallyPaused)
    }

    @discardableResult
    func addApplicationRule(
        bundleIdentifier: String,
        condition: ApplicationRuleCondition = .isFullscreen,
        action: ApplicationRuleAction = .pause
    ) -> UUID? {
        guard applicationRulesAreEditable else { return nil }
        let trimmedIdentifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ApplicationBundleIdentifierKey.isValidForPersistence(trimmedIdentifier) else {
            applicationRulesMessage = "Enter a valid macOS bundle identifier, such as com.example.App."
            return nil
        }

        let rule = ApplicationRule(
            bundleIdentifier: trimmedIdentifier,
            condition: condition,
            action: action
        )
        var rules = applicationRules.rules
        rules.append(rule)
        commitApplicationRules(ApplicationRuleSet(rules: rules))
        return rule.id
    }

    @discardableResult
    func updateApplicationRule(_ rule: ApplicationRule) -> Bool {
        guard applicationRulesAreEditable else { return false }
        let trimmedIdentifier = rule.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            ApplicationBundleIdentifierKey.isValidForPersistence(trimmedIdentifier),
            ApplicationRule.supportedPriorityRange.contains(rule.priority),
            let index = applicationRules.rules.firstIndex(where: { $0.id == rule.id })
        else {
            applicationRulesMessage = "The rule has an invalid bundle identifier or priority."
            return false
        }

        var rules = applicationRules.rules
        var normalizedRule = rule
        normalizedRule.bundleIdentifier = trimmedIdentifier
        rules[index] = normalizedRule
        commitApplicationRules(ApplicationRuleSet(rules: rules))
        return true
    }

    func removeApplicationRule(id: UUID) {
        guard applicationRulesAreEditable else { return }
        let rules = applicationRules.rules.filter { $0.id != id }
        guard rules.count != applicationRules.rules.count else { return }
        commitApplicationRules(ApplicationRuleSet(rules: rules))
    }

    private func commitApplicationRules(_ ruleSet: ApplicationRuleSet) {
        applicationRules = ruleSet
        applicationRulesMessage = nil
        policyMonitor.updateApplicationRules(ruleSet)
        scheduleApplicationRulesPersistence()
    }

    /// Updates lifecycle policy without replacing the active renderer. These
    /// settings must never make a wallpaper flash.
    func playbackPolicySettingsDidChange() {
        policyMonitor.updatePreferences(settings.playbackPreferences)
        publishNativePlaybackPreferences()
    }

    /// Keeps Settings coverage readouts live even when no wallpaper currently
    /// owns the normal playback-policy polling lifecycle.
    func refreshPlaybackCoverageForSettings() {
        guard !policyMonitor.isRunning else { return }
        policyMonitor.refresh()
    }

    /// Rebuilds only for settings that change the renderer's construction.
    func rendererSettingsDidChange() {
        reapplyActiveWallpaper { _ in true }
    }

    func frameRateSettingDidChange() {
        reapplyActiveWallpaper { $0 == .scene || $0 == .web }
    }

    func qualitySettingDidChange() {
        reapplyActiveWallpaper { $0 == .scene }
    }

    func renderResolutionSettingDidChange() {
        reapplyActiveWallpaper { $0 == .scene || $0 == .web || $0 == .video }
    }

    func displayModeSettingDidChange() {
        reapplyActiveWallpaper(when: Self.displayModeRequiresRendererRebuild)
    }

    nonisolated static func displayModeRequiresRendererRebuild(_ kind: WallpaperKind) -> Bool {
        switch kind {
        case .scene, .image, .web, .video:
            true
        case .application, .unknown:
            false
        }
    }

    private func displayTopologyDidChange() {
        // Display frames are launch-time inputs for the Scene helper. Advance
        // every active manager's topology revision so a same-project apply is
        // a real provider rebuild rather than an in-place Scene switch that
        // would keep stale window geometry.
        sceneRuntime.displayTopologyDidChange()
        if let pendingScene {
            restartPendingScene(pendingScene)
            return
        }
        guard appleMediaApplyTask == nil else { return }

        guard let activeProject = projects.first(where: { $0.id == appliedProjectID }) else {
            // Per-display assignments can own Scene providers even without a
            // default wallpaper. Reapply them so retained displays also pick
            // up their new origin, size, and scale.
            reconcileDisplayAssignments()
            return
        }

        if activeProject.kind == .scene {
            // A Scene helper is permanently bound to the screen selected at
            // launch, so reconnects and arrangement changes require a fresh
            // target set.
            apply(project: activeProject, remember: false)
        } else {
            // DesktopWindowController already rebuilt the default renderer
            // windows. Restore any stable-UUID per-display overrides as well.
            reconcileDisplayAssignments()
        }
    }

    func sceneRendererSettingDidChange() {
        sceneMediaSettingDidChange()
        // Script and capture permissions are launch flags. Retire old helpers
        // before a replacement can fail or wait for its first frame.
        let overrides = cancelDisplaySceneTasks()
        sceneHandoff.cancel()
        sceneRuntime.stopAndRelease()
        guard settings.enablesExperimentalSceneRuntime else { return }
        reapplyActiveWallpaper { $0 == .scene }
        // A pending default Scene restores its overrides after the first frame.
        if pendingScene == nil { restartDisplayScenes(overrides) }
    }

    func sceneMediaSettingDidChange() {
        sceneRuntime.setMediaSharing(settings.enablesExperimentalSceneRuntime && settings.allowsSceneScripts
            && settings.allowsSceneMediaIntegration)
    }

    private func reapplyActiveWallpaper(when settingApplies: (WallpaperKind) -> Bool) {
        policyMonitor.updatePreferences(settings.playbackPreferences)
        if let pendingScene {
            if settingApplies(.scene) { restartPendingScene(pendingScene) }
            return
        }
        guard appleMediaApplyTask == nil,
              let project = projects.first(where: { $0.id == appliedProjectID }),
              settingApplies(project.kind) else { return }
        apply(project: project, remember: false)
    }

    func muteSettingDidChange() {
        // Audio changes are live, including per-display overrides and providers
        // waiting for their first frame. Reapplying would reset the Scene clock.
        sceneRuntime.setUserMuted { id in
            id.flatMap { self.presentationValues[$0]?.muteOverride } ?? self.settings.muteAudio
        }
        desktopController.setMuted(settings.muteAudio)
    }

    func interactionSettingDidChange() {
        guard let project = projects.first(where: { $0.id == appliedProjectID }) else { return }
        if project.kind == .scene {
            rendererSettingsDidChange()
        } else {
            desktopController.setAllowsInteraction(settings.allowsInteraction)
        }
    }

    func presentation(for project: WallpaperProject) -> WallpaperPresentation {
        presentationValues[project.id]?.resolved(scale: settings.scaling) ?? .inheriting(scale: settings.scaling)
    }

    func setPresentation(_ value: WallpaperPresentation, for project: WallpaperProject) {
        var normalized = value.resolved(scale: settings.scaling)
        normalized.normalize()
        let baseline = WallpaperPresentation.inheriting(scale: settings.scaling)
        presentationValues[project.id] = normalized == baseline ? nil : normalized
        schedulePresentationPersistence()

        if appliedProjectID == project.id {
            pictureMonitor?.mode = normalized.pictureMode
            updateNativePresentationIfAvailable(normalized, for: project)
        }
        let muted = normalized.audioMuted(defaultMuted: settings.muteAudio)
        if project.kind == .scene {
            if !sceneRuntime.applyPresentation(normalized, muted: normalized.muteOverride ?? settings.muteAudio, for: project),
               appliedProjectID == project.id {
                rendererSettingsDidChange()
            }
        } else {
            desktopController.applyPresentation(normalized, muted: muted, projectID: project.id)
        }
    }

    func resetPresentation(for project: WallpaperProject) {
        setPresentation(.inheriting(scale: settings.scaling), for: project)
    }

    func presentationIsModified(for project: WallpaperProject) -> Bool {
        presentationValues[project.id] != nil
    }

    private func updateNativePresentationIfAvailable(
        _ presentation: WallpaperPresentation,
        for project: WallpaperProject
    ) {
        guard settings.syncScreenSaver,
              NativeWallpaperExtensionPublisher.isBundledAndSupported else { return }
        nativePresentationUpdates.submit(projectID: project.id, presentation: presentation)
    }

    /// Applies macOS wallpaper and secure-screen handoff preferences without
    /// rebuilding the active live renderer.
    func systemIntegrationSettingsDidChange() {
        if settings.syncScreenSaver {
            repairSystemIntegrationAfterLaunch()
        }
        guard let project = projects.first(where: { $0.id == appliedProjectID }) else {
            if !settings.syncScreenSaver {
                try? screenSaverHandoff.clear()
            }
            return
        }
        updateSystemIntegrations(for: project)
    }

    /// Re-resolves both live desktop playback and secure-screen publishing.
    /// Preview views observe the same settings directly, so no library reload
    /// or thumbnail invalidation is needed here.
    func motionSettingsDidChange() {
        systemReduceMotionEnabled =
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        enforceCurrentPolicy()

        publishNativePlaybackPreferences()

        guard let project = projects.first(where: { $0.id == appliedProjectID }) else { return }
        updateSystemIntegrations(for: project)
    }

    func sceneRuntimeEnabledDidChange() {
        sceneMediaSettingDidChange()
        guard !settings.enablesExperimentalSceneRuntime else { return }
        _ = cancelDisplaySceneTasks()
        preparation.invalidate()
        preparationWorker?.cancel()
        scenePropertyUpdateTask?.cancel()
        if pendingScene != nil {
            // A queued Scene can still be waiting on an image or video desktop.
            // Turning off Scene playback must leave that desktop in place.
            sceneApplyGeneration = UUID()
            sceneHandoff.cancel()
            pendingScene = nil
            applyLifecycle = appliedProjectID.map { .active(projectID: $0) } ?? .idle
        }
        sceneRuntime.stopAndRelease()
        guard projects.first(where: { $0.id == appliedProjectID })?.kind == .scene else { return }
        invalidateSystemIntegrationUpdate()
        try? screenSaverHandoff.clear()
        policyMonitor.stop()
        appliedProjectID = nil
        applyLifecycle = .idle
        settings.lastAppliedProjectID = nil
        settings.lastAppliedDirectoryPath = nil
        notice = UserNotice(message: "Scene playback was disabled.", style: .info)
    }

    func applicationPresentationDidChange() {
        ApplicationPresentationController.shared.configure(
            hidesDockIcon: settings.hidesDockIcon
        )
    }

    func enableLaunchAtLoginByDefaultIfNeeded() {
        do {
            try launchAtLoginController.enableByDefaultIfNeeded()
        } catch {
            // Keep startup quiet. The General settings toggle remains the
            // explicit retry path if macOS rejects automatic registration.
        }
        launchesAtLogin = launchAtLoginController.isEnabled
    }

    func appearanceSettingDidChange() {
        ApplicationAppearanceController.apply(settings.appearance)
    }

    /// Reconciles every local presentation surface with the app-wide content
    /// safety policy. This constraint sits before ordinary facets so clearing
    /// filters, opening a playlist, or restoring at launch cannot reveal a
    /// Questionable or Mature wallpaper while the preference is disabled.
    func contentSafetySettingsDidChange() {
        updateTitleIndex(titleIndex.configuration)
        var query = libraryQuery
        if settings.showsMatureContent {
            if query.selectedContentRatings == [.everyone],
               query.excludedContentRatings.isEmpty {
                query.selectedContentRatings.removeAll()
            }
        } else {
            query.selectedContentRatings = [.everyone]
            query.excludedContentRatings.remove(.questionable)
            query.excludedContentRatings.remove(.mature)
        }
        libraryQuery = query
        rebuildLibraryFilterCounts()
        rebuildAvailableLibraryFacets()
        rebuildVisibleProjects()

        if !settings.showsMatureContent,
           let activeProject = projects.first(where: { $0.id == appliedProjectID }),
           activeProject.contentRating.isRestrictedMatureContent {
            clearWallpaper()
            notice = UserNotice(
                message: "The active wallpaper was stopped because mature content is hidden.",
                style: .info
            )
        }
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            try launchAtLoginController.setEnabled(enabled)
            launchesAtLogin = launchAtLoginController.isEnabled
            notice = UserNotice(
                message: launchesAtLogin
                    ? "Keira will start quietly when you log in."
                    : "Keira will no longer start at login.",
                style: .success
            )
        } catch {
            launchesAtLogin = launchAtLoginController.isEnabled
            notice = UserNotice(
                message: "Launch at login could not be changed: \(error.localizedDescription)",
                style: .error
            )
        }
    }

    func installScreenSaver() {
        do {
            let result = try installBundledScreenSaver()
            notice = UserNotice(
                message: result == .unchanged
                    ? "Keira Screen Saver is already up to date."
                    : "Keira Screen Saver is installed.",
                style: .success
            )
        } catch {
            notice = UserNotice(
                message: "The screen saver could not be installed: \(error.localizedDescription)",
                style: .error
            )
        }
    }

    /// Keeps both integration bundles healthy without reopening System Settings
    /// or asking the user to repeat a selection. Existing saver installations
    /// are replaced only when their bundled bytes changed.
    func repairSystemIntegrationAfterLaunch() {
        let recoveryMarkerURL = KeiraFileSystemPaths.current
            .nativeProviderUpdateRecoveryMarkerURL
        guard settings.syncScreenSaver else {
            try? FileManager.default.removeItem(at: recoveryMarkerURL)
            return
        }

        if screenSaverInstalled {
            do {
                _ = try installBundledScreenSaver()
            } catch {
                Self.logger.warning(
                    "Startup screen saver refresh failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }

        guard NativeWallpaperExtensionPublisher.isBundledAndSupported else { return }
        nativeStartupRepairTask?.cancel()
        let publisher = nativeWallpaperPublisher
        nativeStartupRepairTask = Task {
            do {
                try await publisher.ensureBundledExtensionRegistration()
                try Task.checkCancellation()
                await publisher.reconcileManagedPublicationStorage()
                try await publisher.refreshAfterProviderUpdate(markerURL: recoveryMarkerURL)
            } catch is CancellationError {
                return
            } catch {
                Self.logger.warning(
                    "Startup native provider registration repair failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    private func installBundledScreenSaver() throws -> ScreenSaverInstaller.InstallationResult {
        guard let sourceURL = Bundle.main.resourceURL?
            .appendingPathComponent("Keira.saver", isDirectory: true),
              FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try screenSaverInstaller.install(
            sourceURL: sourceURL,
            destinationURL: Self.installedScreenSaverURL
        )
    }

    func openScreenSaverSettings() {
        SystemSettingsNavigator.openScreenSaverSettings()
    }

    func openWallpaperSettings() {
        SystemSettingsNavigator.openWallpaperSettings()
    }

    /// Rebuild the active catalog entry, repair the embedded provider registration,
    /// and refresh System Settings' provider cache. macOS still owns the final
    /// one-time provider selection; everything before that click is repaired
    /// automatically and idempotently.
    func repairNativeWallpaperSetup() {
        guard let projectID = appliedProjectID,
              let project = projects.first(where: { $0.id == projectID }) else {
            _ = SystemSettingsNavigator.openWallpaperSettings()
            return
        }
        nativeSetupRepairTask?.cancel()
        let publisher = nativeWallpaperPublisher
        nativeSetupRepairTask = Task { [weak self] in
            guard let self else { return }
            self.notice = UserNotice(
                message: "Repairing animated Lock Screen integration…",
                style: .info
            )
            do {
                try await publisher.repairBundledExtensionRegistration()
                try Task.checkCancellation()
                self.updateSystemIntegrations(for: project)
                let integrationTask = self.systemIntegrationTask
                await integrationTask?.value
                try Task.checkCancellation()
                guard await SystemSettingsNavigator.refreshAndOpenWallpaperSettings() else {
                    throw NativeWallpaperExtensionPublisher.PublisherError.unavailable
                }
                try await publisher.waitUntilProviderIsDiscoverable()
                self.notice = UserNotice(
                    message: "Animated Lock Screen setup repaired. Choose Keira in Wallpaper Settings.",
                    style: .success
                )
            } catch is CancellationError {
                return
            } catch {
                self.notice = UserNotice(
                    message: "Animated Lock Screen repair failed: \(error.localizedDescription)",
                    style: .error
                )
            }
        }
    }

    /// Re-check the one-time System Settings handoff when Keira becomes active.
    /// The short bounded poll covers WallpaperAgent launching the extension
    /// after System Settings returns focus. A live Scene is reapplied once so
    /// its renderer can rotate a fresh native session token; picture and video
    /// contexts already switch through the published active-selection handoff.
    func nativeWallpaperActivationMayHaveChanged() {
        guard let projectID = nativeWallpaperActivationPendingProjectID,
              appliedProjectID == projectID else { return }
        nativeActivationRefreshTask?.cancel()
        nativeActivationRefreshTask = Task { [weak self] in
            for attempt in 0..<50 {
                guard let self,
                      self.nativeWallpaperActivationPendingProjectID == projectID,
                      self.pendingScene == nil, self.appleMediaApplyTask == nil,
                      self.appliedProjectID == projectID else { return }
                if NativeWallpaperExtensionPublisher.isReady {
                    self.nativeWallpaperActivationPendingProjectID = nil
                    if let project = self.projects.first(where: { $0.id == projectID }),
                       project.kind == .scene {
                        self.startSceneApply(project: project, remember: false)
                    } else {
                        self.notice = UserNotice(
                            message: "Keira's native Lock Screen wallpaper is active.",
                            style: .success
                        )
                    }
                    return
                }
                if attempt + 1 < 50 {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }

    func openDisplaySettings() {
        SystemSettingsNavigator.openDisplaySettings()
    }

    func savedCompanionToken() -> String {
        (try? CompanionTokenStore().readToken()) ?? ""
    }

    func syncFromCompanion(address: String, token: String) {
        guard !isCompanionSyncing else { return }
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = URL(string: trimmedAddress) else {
            companionSyncMessage = "Enter the companion address shown on the Windows PC."
            return
        }

        isCompanionSyncing = true
        lastCompanionSyncAttempt = Date()
        companionSyncProgress = CompanionSyncProgress(phase: .fetchingManifest)
        companionSyncMessage = "Connecting to the Windows companion…"
        companionSyncTask = Task { [weak self] in
            guard let self else { return }
            do {
                let tokenStore = CompanionTokenStore()
                let client = try CompanionSyncClient(baseURL: baseURL, token: token)
                let report = try await client.sync { [weak self] progress in
                    Task { @MainActor in
                        self?.companionSyncProgress = progress
                        self?.companionSyncMessage = Self.description(for: progress)
                    }
                }

                try tokenStore.saveToken(token)
                settings.companionBaseURLString = trimmedAddress
                settings.addLibraryRoot(CompanionSyncClient.defaultDestinationRoot)
                isCompanionSyncing = false
                companionSyncProgress = nil
                companionSyncMessage = report.installedItemIDs.isEmpty
                    ? "All \(report.unchangedItemIDs.count) mirrored wallpapers are already current."
                    : "Installed or updated \(report.installedItemIDs.count) wallpaper\(report.installedItemIDs.count == 1 ? "" : "s")."
                refresh()
                notice = UserNotice(message: companionSyncMessage ?? "Workshop sync completed.", style: .success)
            } catch is CancellationError {
                isCompanionSyncing = false
                companionSyncProgress = nil
                companionSyncMessage = "Sync cancelled. Existing wallpapers were left unchanged."
            } catch {
                isCompanionSyncing = false
                companionSyncProgress = nil
                companionSyncMessage = error.localizedDescription
                notice = UserNotice(message: error.localizedDescription, style: .error)
            }
        }
    }

    func cancelCompanionSync() {
        companionSyncTask?.cancel()
    }

    func propertyValue(for property: WallpaperProperty, in project: WallpaperProject) -> JSONValue? {
        propertyValues[project.id]?[property.id] ?? Self.defaultValue(for: property)
    }

    private func updateProperties(_ values: [String: JSONValue], in project: WallpaperProject) {
        let defaults = Self.defaultPropertyValues(for: project)
        let changes = values.filter { defaults[$0.key] != $0.value }
        propertyOverrides[project.id] = changes.isEmpty ? nil : changes
        propertyValues[project.id] = values
        schedulePropertyPersistence()
        applyPropertyValues(to: project)
    }

    func setPropertyValue(_ value: JSONValue, for property: WallpaperProperty, in project: WallpaperProject) {
        var values = propertyValues[project.id] ?? Self.defaultPropertyValues(for: project)
        values[property.id] = value
        updateProperties(values, in: project)
    }

    func resetProperty(_ property: WallpaperProperty, in project: WallpaperProject) {
        var values = propertyValues[project.id] ?? Self.defaultPropertyValues(for: project)
        values[property.id] = Self.defaultValue(for: property)
        updateProperties(values, in: project)
    }

    func resetAllProperties(in project: WallpaperProject) {
        updateProperties(Self.defaultPropertyValues(for: project), in: project)
    }

    func presets(for project: WallpaperProject) -> [WallpaperPreset] {
        (wallpaperPresets[project.id] ?? []).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func saveWallpaperPreset(named rawName: String, for project: WallpaperProject) {
        guard let name = WallpaperPreset.validatedName(rawName) else {
            presentNotice(UserNotice(message: "Use a preset name of 1 to 80 characters.", style: .warning))
            return
        }
        var saved = wallpaperPresets[project.id] ?? []
        guard !saved.contains(where: { WallpaperPreset.nameKey($0.name) == WallpaperPreset.nameKey(name) }) else {
            presentNotice(UserNotice(message: "A preset with that name already exists.", style: .warning))
            return
        }
        guard saved.count < WallpaperPreset.maximumPerWallpaper else {
            presentNotice(UserNotice(message: "This wallpaper already has 32 presets.", style: .warning))
            return
        }
        saved.append(WallpaperPreset.capture(
            named: name,
            presentation: presentation(for: project),
            definitions: project.properties,
            overrides: propertyValues[project.id] ?? [:]
        ))
        saveWallpaperPresets(saved, for: project)
    }

    func applyWallpaperPreset(_ id: UUID, to project: WallpaperProject) {
        guard let preset = wallpaperPresets[project.id]?.first(where: { $0.id == id }) else { return }
        let previousOverrides = propertyValues[project.id] ?? [:]
        let overrides = preset.applyingProperties(to: project.properties, currentOverrides: previousOverrides)
        if overrides != previousOverrides {
            updateProperties(overrides, in: project)
        }
        if preset.presentation != presentation(for: project) {
            setPresentation(preset.presentation, for: project)
        }
    }

    func deleteWallpaperPreset(_ id: UUID, from project: WallpaperProject) {
        guard let saved = wallpaperPresets[project.id], saved.contains(where: { $0.id == id }) else { return }
        saveWallpaperPresets(saved.filter { $0.id != id }, for: project)
    }

    func importWallpaperPreset(for project: WallpaperProject) {
        guard wallpaperPresetLoadError == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Wallpaper Preset"
        panel.prompt = "Import"
        panel.allowedContentTypes = [.json]
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            do {
                let imported = try await Task.detached(priority: .utility) {
                    try WallpaperPresetExchange.read(from: url, for: project)
                }.value
                var saved = wallpaperPresets[project.id] ?? []
                guard saved.count < WallpaperPreset.maximumPerWallpaper else {
                    presentNotice(UserNotice(message: "This wallpaper already has 32 presets.", style: .warning))
                    return
                }
                let name = WallpaperPreset.importedName(imported.name, among: saved)
                saved.append(WallpaperPreset(
                    id: imported.id, name: name, presentation: imported.presentation, properties: imported.properties
                ))
                if saveWallpaperPresets(saved, for: project) {
                    presentNotice(UserNotice(message: "Imported preset “\(name)”.", style: .success))
                }
            } catch {
                presentNotice(UserNotice(message: "Could not import preset. \(error.localizedDescription)", style: .error))
            }
        }
    }

    func exportWallpaperPreset(_ id: UUID, from project: WallpaperProject) {
        guard let preset = wallpaperPresets[project.id]?.first(where: { $0.id == id }) else { return }
        let panel = NSSavePanel()
        panel.title = "Export Wallpaper Preset"
        panel.prompt = "Export"
        panel.nameFieldStringValue = "wallpaper-preset.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try WallpaperPresetExchange.write(preset, for: project, to: url)
                }.value
                presentNotice(UserNotice(message: "Exported preset “\(preset.name)”.", style: .success))
            } catch {
                presentNotice(UserNotice(message: "Could not export preset. \(error.localizedDescription)", style: .error))
            }
        }
    }

    @discardableResult
    private func saveWallpaperPresets(_ presets: [WallpaperPreset], for project: WallpaperProject) -> Bool {
        guard wallpaperPresetLoadError == nil else { return false }
        var updated = wallpaperPresets
        updated[project.id] = presets.isEmpty ? nil : presets
        do {
            try wallpaperPresetPersistence.save(updated)
            wallpaperPresets = updated
            return true
        } catch {
            presentNotice(UserNotice(message: "Could not save presets. \(error.localizedDescription)", style: .error))
            return false
        }
    }

    func propertyIsModified(_ property: WallpaperProperty, in project: WallpaperProject) -> Bool {
        propertyValue(for: property, in: project) != Self.defaultValue(for: property)
    }

    var selectedProjectHasModifiedProperties: Bool {
        guard let project = selectedProject else { return false }
        return hasModifiedProperties(in: project)
    }

    func hasModifiedProperties(in project: WallpaperProject) -> Bool {
        project.properties.contains { propertyIsModified($0, in: project) }
    }

    func reloadSceneProperties() {
        guard let project = projects.first(where: { $0.id == appliedProjectID }),
              project.kind == .scene else { return }
        startSceneApply(project: project, remember: false)
    }

    /// Resolve the deterministic native entry before renderer startup. The
    /// renderer must receive this entry on every launch, even when WallpaperAgent
    /// is already hosting it: Keira and the extension can restart independently,
    /// and a fresh provider must never inherit the previous process's Scene
    /// descriptor. First activation publishes the catalog entry; macOS keeps
    /// provider selection user-owned in Wallpaper Settings.
    private func prepareNativeSceneIntegrationIfNeeded(
        for project: WallpaperProject
    ) async throws -> NativeSceneIntegrationPreparation? {
        // Once the exact native surface timed out, avoid doing more catalog and
        // preview preparation for a route the Scene manager will deliberately
        // bypass. The post-apply integration task may still refresh the static
        // fallback without delaying the live desktop renderer.
        let extensionIsAvailable = NativeWallpaperExtensionPublisher.isBundledAndSupported
        guard sceneRuntime.permitsNativeSceneRoute, settings.displayMode != .spanDisplays,
              let entryID = NativeWallpaperExtensionPublisher.sceneSessionEntryID(
                  projectID: project.id,
                  syncScreenSaver: settings.syncScreenSaver,
                  extensionIsAvailable: extensionIsAvailable
              ),
              NativeWallpaperExtensionPublisher.hasAnyLiveDesktopHost else { return nil }
        let exactEntryHasLiveHost = NativeWallpaperExtensionPublisher.canRouteSceneNatively(
            projectID: project.id
        )

        if !NativeWallpaperExtensionPublisher.sceneRequiresPrepublication(
            syncScreenSaver: settings.syncScreenSaver, extensionIsAvailable: extensionIsAvailable,
            exactEntryHasLiveHost: exactEntryHasLiveHost
        ) {
            // A retained entry may still carry a crop from before the upgrade.
            // Neutralize it before attaching the already-framed IOSurface.
            if NativeWallpaperExtensionPublisher.requiresFramedScenePixels {
                try? await nativeWallpaperPublisher.updatePresentation(
                    projectID: project.id, presentation: presentation(for: project)
                )
            }
            return NativeSceneIntegrationPreparation(representativeImageURL: nil, publishedEntryID: entryID)
        }

        // publish() prefers its existing validated Scene raster. Avoid creating a
        // second preview before the renderer starts when revisiting a wallpaper.
        let representativeImageURL: URL?
        do {
            if await nativeWallpaperPublisher.hasCachedSceneFallback(for: project.id) {
                representativeImageURL = nil
            } else {
                representativeImageURL = try await systemWallpaperSynchronizer
                    .representativeImageURL(for: project)
            }
            try Task.checkCancellation()
            guard settings.syncScreenSaver else { return nil }
            let result = try await nativeWallpaperPublisher.publish(
                project: project,
                representativeImageURL: representativeImageURL,
                scaling: presentation(for: project).scaling,
                presentation: presentation(for: project)
            )
            guard result.activation == .live else {
                if result.activation == .activationRequired {
                    nativeWallpaperActivationPendingProjectID = project.id
                }
                return nil
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Retry integration after the desktop window has a working frame.
            return nil
        }

        return NativeSceneIntegrationPreparation(
            representativeImageURL: representativeImageURL,
            publishedEntryID: entryID
        )
    }

    private var canPrepareScene: Bool {
        settings.enablesExperimentalSceneRuntime && Bundle.main.bundleURL.pathExtension == "app"
            && DesktopScenePreparation.allowed(policyMonitor.state, thermal: ProcessInfo.processInfo.thermalState)
    }

    private func preparationKey(_ project: WallpaperProject) -> DesktopScenePreparation.Key? {
        guard settings.displayMode != .spanDisplays,
              let display = ConnectedDisplayDescriptor.current.first(where: \.isPrimary) else { return nil }
        return .init(project: project, presentation: presentation(for: project),
                     properties: propertyValues[project.id] ?? [:], quality: settings.quality,
                     options: settings.sceneQualityOptions, resolution: settings.renderResolutionScale,
                     display: display, assetsPath: settings.sceneAssetsDirectoryPath,
                     libraryRoots: settings.customLibraryRoots, scriptsEnabled: settings.allowsSceneScripts)
    }

    func scheduleScenePreparation(_ project: WallpaperProject, priority: Bool = true) {
        // This runs on selection. Leave power refresh and file checks to the
        // worker, including when a newer selection supersedes this request.
        guard project.kind == .scene, canPrepareScene, isContentVisible(project), !isHidden(project),
              project.id != appliedProjectID, project.id != applyingSceneProjectID else { return }
        preparation.enqueue(project.id, priority: priority)
        startPreparationWorker()
    }

    private func startPreparationWorker() {
        guard preparationWorker == nil, !preparation.queue.isEmpty, canPrepareScene,
              applyingSceneProjectID == nil else { return }
        preparationWorker = Task(priority: .background) { [weak self] in
            defer {
                self?.preparationWorker = nil
                self?.startPreparationWorker()
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.refreshPowerBeforePlayback()
                guard let self, self.canPrepareScene, self.applyingSceneProjectID == nil,
                      let id = self.preparation.next() else { return }
                guard id != self.appliedProjectID, let project = self.project(withID: id),
                      project.kind == .scene, !self.isHidden(project) else { continue }
                let canApply = await Task.detached(priority: .background) { project.canApply }.value
                guard !Task.isCancelled, self.canPrepareScene, self.applyingSceneProjectID == nil else { return }
                guard canApply, id != self.appliedProjectID, self.project(withID: id) == project,
                      !self.isHidden(project), let key = self.preparationKey(project),
                      self.preparation.image(for: key) == nil else { continue }
                let helper = SceneRuntimeManager()
                defer { helper.stopAndRelease() }
                do {
                    try await helper.apply(
                        project: project, runtimePath: "", assetsPath: key.assetsPath,
                        customLibraryRoots: key.libraryRoots, frameRate: 10, quality: key.quality,
                        sceneQualityOptions: key.options, renderResolutionScale: key.resolution,
                        scaling: key.presentation.scaling, muted: true, allowsInteraction: false,
                        allowsAudioResponse: false, allowsSceneScripts: false, userProperties: key.properties,
                        presentation: key.presentation, preparingDesktopScene: true
                    )
                    // Script initialization can change visibility. Only reuse a still
                    // from a live apply when scripts are enabled.
                    if !key.scriptsEnabled, let data = helper.takeRenderedSnapshotData(),
                       let image = await DesktopScenePreparation.thumbnail(data),
                       !Task.isCancelled, self.canPrepareScene {
                        self.preparation.remember(image, for: key)
                    }
                } catch { continue } // Speculation must never change live playback or its errors.
            }
        }
    }

    private func restartPendingScene(_ request: SceneApplyHandoff.Request) {
        // A display or settings change invalidates the inputs of an issued
        // command. A queued command will read the new inputs when it runs.
        sceneHandoff.invalidateIssuedRequest()
        canWithdrawSceneSelection = false
        startSceneApply(project: request.project, remember: request.remember)
    }

    private func beginSceneRequest(_ request: SceneApplyHandoff.Request) {
        scenePropertyUpdateTask?.cancel()
        invalidateSystemIntegrationUpdate()
        sceneApplyGeneration = request.generation
        if pendingScene == nil { canWithdrawSceneSelection = true }
        pendingScene = request
        applyLifecycle = .loading(projectID: request.project.id)
        notice = nil
    }

    private func startSceneApply(
        project: WallpaperProject, remember: Bool, notBefore: ContinuousClock.Instant? = nil
    ) {
        guard settings.enablesExperimentalSceneRuntime else {
            let message = "Enable Scene wallpapers in Settings → Scene Wallpapers first."
            applyLifecycle = .failed(projectID: project.id, message: message)
            notice = UserNotice(
                message: message,
                style: .warning
            )
            return
        }

        refreshPowerBeforePlayback()
        let request = SceneApplyHandoff.Request(project: project, remember: remember)
        let generation = request.generation
        beginSceneRequest(request)

        preparationWorker?.cancel()
        sceneHandoff.submit(preservingLiveScene: appliedProjectID != nil && sceneRuntime.isRunning) { [weak self] in
            if let notBefore {
                do { try await Task.sleep(until: notBefore, clock: .continuous) }
                catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            let key = self.preparationKey(project)
            let still = self.settings.displayMode == .perDisplay ? nil : key.flatMap { self.preparation.showWhileLoading($0) }
            defer { still?.orderOut(nil) }
            do {
                let nativeScenePreparation = try await self
                    .prepareNativeSceneIntegrationIfNeeded(for: project)
                try Task.checkCancellation()
                guard self.sceneApplyGeneration == generation else { return }
                let targetDisplayIdentifiers: [String] = switch self.settings.displayMode {
                case .primaryDisplay:
                    ConnectedDisplayDescriptor.current.filter(\.isPrimary).map(\.id)
                case .spanDisplays:
                    []
                case .allDisplays, .perDisplay:
                    ConnectedDisplayDescriptor.current.map(\.id)
                }
                guard self.settings.enablesExperimentalSceneRuntime else { throw CancellationError() }
                self.canWithdrawSceneSelection = false
                try await self.sceneHandoff.withProvider(request) {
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
                        nativeWallpaperEntryID: self.settings.displayMode == .spanDisplays
                            ? nil : nativeScenePreparation?.publishedEntryID,
                        targetDisplayIdentifiers: targetDisplayIdentifiers,
                        presentation: self.presentation(for: project),
                        spansDisplays: self.settings.displayMode == .spanDisplays
                    )
                }
                try Task.checkCancellation()
                // A successful switch is already visible, even when another
                // selection is queued. Keep its identity as the last working
                // wallpaper in case that next selection fails.
                guard self.pendingScene != nil else { return }

                // The coordinator also serves one-off per-display overrides,
                // so it cannot infer that this call represents the complete
                // default output set. Reconcile only after every requested
                // provider is ready; failed replacements retain the last
                // working display set.
                self.sceneRuntime.reconcileDisplays(
                    connectedIdentifiers: Set(targetDisplayIdentifiers)
                )
                if self.settings.displayMode == .perDisplay {
                    self.reconcileDisplayAssignments()
                }

                self.desktopController.stopAndRelease()
                self.appliedProjectID = project.id
                if remember {
                    self.settings.lastAppliedProjectID = project.id
                    self.settings.lastAppliedDirectoryPath = project.directoryURL.path
                }
                self.startMonitoringPlayback()
                // Only the latest selection owns the loading state and snapshots.
                guard self.sceneApplyGeneration == generation else { return }
                self.notice = nil
                self.pendingScene = nil
                self.applyLifecycle = .active(projectID: project.id)
                still?.orderOut(nil)
                self.startPreparationWorker()
                var representativeImageURL = nativeScenePreparation?.representativeImageURL
                var rendererSnapshotURL: URL?
                if let snapshotData = await self.sceneRuntime.renderedSnapshot(for: project.id),
                   let renderedSnapshotURL = try? await self.systemWallpaperSynchronizer
                       .storeRenderedSnapshot(snapshotData, projectID: project.id) {
                    guard self.sceneApplyGeneration == generation, !Task.isCancelled else { return }
                    if let key, let image = await DesktopScenePreparation.thumbnail(snapshotData) {
                        guard self.sceneApplyGeneration == generation, !Task.isCancelled else { return }
                        self.preparation.remember(image, for: key)
                    }
                    rendererSnapshotURL = renderedSnapshotURL
                    representativeImageURL = renderedSnapshotURL
                    if self.settings.syncScreenSaver,
                       NativeWallpaperExtensionPublisher.isBundledAndSupported {
                        _ = try? await self.nativeWallpaperPublisher
                           .persistRenderedSceneFallback(
                               projectID: project.id,
                               imageURL: renderedSnapshotURL
                           )
                    }
                }
                try Task.checkCancellation()
                guard self.sceneApplyGeneration == generation else { return }
                if rendererSnapshotURL == nil, nativeScenePreparation != nil,
                   let liveFallbackURL = try? await self.nativeWallpaperPublisher
                       .persistLiveSceneFallback(projectID: project.id) {
                    if rendererSnapshotURL == nil {
                        representativeImageURL = liveFallbackURL
                    }
                }
                guard self.sceneApplyGeneration == generation, !Task.isCancelled else { return }
                self.updateSystemIntegrations(
                    for: project,
                    representativeImageURL: representativeImageURL,
                    allowsStaticDesktopSynchronization: remember
                )
            } catch is CancellationError {
                // A newer Apply or a settings/property update owns state when
                // the generation changed. If policy stopped this same pending
                // launch, no Scene remains active and the old badge/restore
                // path must not claim otherwise.
                if self.sceneApplyGeneration == generation,
                   !self.sceneRuntime.isRunning,
                   self.projects.first(where: { $0.id == self.appliedProjectID })?.kind == .scene {
                    self.appliedProjectID = nil
                    self.settings.lastAppliedProjectID = nil
                    self.settings.lastAppliedDirectoryPath = nil
                }
                if self.sceneApplyGeneration == generation {
                    self.applyLifecycle = self.appliedProjectID.map {
                        .active(projectID: $0)
                    } ?? .idle
                }
            } catch {
                guard self.sceneApplyGeneration == generation else { return }
                if !self.sceneRuntime.isRunning,
                   self.projects.first(where: { $0.id == self.appliedProjectID })?.kind == .scene {
                    self.appliedProjectID = nil
                    self.settings.lastAppliedProjectID = nil
                    self.settings.lastAppliedDirectoryPath = nil
                }
                self.applyLifecycle = .failed(
                    projectID: project.id,
                    message: error.localizedDescription
                )
                self.notice = UserNotice(message: error.localizedDescription, style: .error)
            }
            if self.sceneApplyGeneration == generation {
                self.pendingScene = nil
            }
        }
    }

    private func scheduleScenePropertyUpdate(for project: WallpaperProject) {
        scenePropertyUpdateTask?.cancel()
        scenePropertyUpdateTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(300))
                try Task.checkCancellation()
                guard let self, self.pendingScene == nil, self.appleMediaApplyTask == nil,
                      self.appliedProjectID == project.id else { return }
                self.startSceneApply(project: project, remember: false)
            } catch {
                return
            }
        }
    }

    private func applyPropertyValues(to project: WallpaperProject) {
        let properties = propertyValues[project.id] ?? [:]
        if project.kind == .scene {
            if !sceneRuntime.applyUserProperties(properties, for: project), appliedProjectID == project.id {
                scheduleScenePropertyUpdate(for: project)
            }
        } else {
            desktopController.applyUserProperties(properties, projectID: project.id)
        }
    }

    // The native provider can own the desktop without a visible AppKit renderer.
    // Publish only when the selected HEIC frame changes, including after wake.
    private func monitorPictureForSystemHandoff(_ project: WallpaperProject, allowsStaticSync: Bool) {
        pictureMonitor = nil
        guard project.isDynamicPicture, let url = project.entryURL,
              let monitor = ApplePictureMonitor(url: url, mode: presentation(for: project).pictureMode)
        else { return }
        pictureMonitor = monitor
        monitor.onChange = { [weak self] _ in
            guard let self, self.appliedProjectID == project.id,
                  !self.applyLifecycle.isLoading || self.applyLifecycle.projectID == project.id,
                  self.settings.syncScreenSaver || self.settings.syncSystemWallpaper else { return }
            self.updateSystemIntegrations(for: project, allowsStaticDesktopSynchronization: allowsStaticSync)
        }
    }

    private func updateSystemIntegrations(
        for project: WallpaperProject,
        representativeImageURL initialRepresentativeImageURL: URL? = nil,
        allowsStaticDesktopSynchronization: Bool = true
    ) {
        invalidateSystemIntegrationUpdate()

        let syncSystemWallpaper = settings.syncSystemWallpaper
        let syncScreenSaver = settings.syncScreenSaver
        let desktopAllowsMotion = desktopWallpaperAllowsMotion
        let lockScreenAllowsMotion = lockScreenWallpaperAllowsMotion
        let scaling = presentation(for: project).scaling
        let nativeActivationReminderWasAlreadyPending =
            nativeWallpaperActivationPendingProjectID == project.id
        if nativeWallpaperActivationPendingProjectID != project.id {
            nativeWallpaperActivationPendingProjectID = nil
        }
        if !syncScreenSaver {
            nativeActivationRefreshTask?.cancel()
            nativeWallpaperActivationPendingProjectID = nil
        }
        guard syncSystemWallpaper || syncScreenSaver else {
            try? screenSaverHandoff.clear()
            if appliedProjectID == project.id {
                applyLifecycle = .active(projectID: project.id)
            }
            return
        }

        applyLifecycle = Self.lifecycleWhileUpdatingSystemIntegrations(for: project.id)

        if !syncScreenSaver {
            try? screenSaverHandoff.clear()
        }

        let generation = UUID()
        systemIntegrationGeneration = generation
        let synchronizer = systemWallpaperSynchronizer
        let handoff = screenSaverHandoff
        let nativePublisher = nativeWallpaperPublisher
        let aerialMediaCache = appleAerialMediaCache
        let picture = appliedProjectID == project.id && project.isDynamicPicture ? pictureMonitor : nil
        let frameIndex = picture?.index
        let pictureURL = picture?.url

        systemIntegrationTask = Task { [weak self] in
            guard let self else { return }
            var representativeImageURL = initialRepresentativeImageURL
            var failures: [String] = []
            var integrationProject = project
            var localAerialVideoURL: URL?
            if let frameIndex, let pictureURL {
                do {
                    let snapshot = try await synchronizer.pictureSnapshotURL(
                        for: pictureURL, projectID: project.id, index: frameIndex
                    )
                    try Task.checkCancellation()
                    integrationProject = Self.replacingEntryURL(in: project, with: snapshot)
                    representativeImageURL = snapshot
                } catch is CancellationError {
                    return
                } catch {
                    integrationProject = Self.replacingEntryURL(in: project, with: pictureURL)
                    failures.append("Could not prepare the current macOS picture frame: \(error.localizedDescription)")
                }
            }
            if NativeWallpaperExtensionPublisher.isBundledAndSupported {
                try? await nativePublisher.updateMotionPreferences(
                    desktopAllowsMotion: desktopAllowsMotion,
                    lockScreenAllowsMotion: lockScreenAllowsMotion
                )
            }

            if syncScreenSaver,
               lockScreenAllowsMotion,
               project.kind == .video,
               let sourceURL = project.entryURL,
               !sourceURL.isFileURL,
               AppleAerialVideoSourcePolicy.allows(sourceURL),
               self.cacheNetworkPreferences.appleMediaNetworkMode.allowsDownloads {
                do {
                    let localURL = try await aerialMediaCache.localVideoURL(
                        for: sourceURL,
                        projectID: project.id
                    )
                    try Task.checkCancellation()
                    localAerialVideoURL = localURL
                    integrationProject = Self.replacingEntryURL(
                        in: project,
                        with: localURL
                    )
                } catch is CancellationError {
                    return
                } catch {
                    failures.append(
                        "The full-resolution Apple Aerial could not be prepared for the Lock Screen: \(error.localizedDescription)"
                    )
                }
            }

            if integrationProject.kind == .web,
               let snapshotData = await self.desktopController.captureRepresentativeImageData() {
                representativeImageURL = try? await synchronizer.storeRenderedSnapshot(
                    snapshotData,
                    projectID: integrationProject.id
                )
            }

            // Resolve and durably stage the full-quality still before either
            // public static synchronization or native publication. Staging is
            // intentionally separate from NSWorkspace: it must never replace
            // an already-selected animated provider.
            if syncSystemWallpaper {
                do {
                    if representativeImageURL == nil {
                        representativeImageURL = try await synchronizer
                            .representativeImageURL(for: integrationProject)
                    }
                    try Task.checkCancellation()
                    if let sourceImageURL = representativeImageURL {
                        // This is routine, deduplicated safety maintenance.
                        // Keep it silent and surface only an actual failure.
                        let backupURL = try await synchronizer.prepareBackupImage(
                            from: sourceImageURL
                        )
                        representativeImageURL = backupURL
                    }
                } catch is CancellationError {
                    return
                } catch {
                    failures.append(
                        "The full-quality wallpaper backup could not be prepared: \(error.localizedDescription)"
                    )
                }
            }

            // The public Screen Saver starts with this image visible behind its
            // AVPlayerLayer and keeps it when the video codec fails. Resolve the
            // bounded, native-resolution frame before writing the handoff so a
            // low-resolution Workshop card is only the last fallback.
            if syncScreenSaver,
               lockScreenAllowsMotion,
               integrationProject.kind == .video,
               representativeImageURL == nil {
                do {
                    representativeImageURL = try await synchronizer
                        .representativeImageURL(for: integrationProject)
                } catch is CancellationError {
                    return
                } catch {
                    // Native video playback can still succeed, and the writer
                    // independently validates the authored preview fallback.
                }
            }

            if syncScreenSaver {
                do {
                    if lockScreenAllowsMotion,
                       integrationProject.kind == .image || integrationProject.kind == .video {
                        try handoff.write(
                            project: integrationProject,
                            scaling: scaling,
                            representativeImageURL: representativeImageURL
                        )
                    } else {
                        if representativeImageURL == nil {
                            representativeImageURL = try await synchronizer
                                .representativeImageURL(for: integrationProject)
                        }
                        try Task.checkCancellation()
                        guard let representativeImageURL else {
                            throw CocoaError(.fileNoSuchFile)
                        }
                        try handoff.write(
                            kind: .image,
                            sourceURL: representativeImageURL,
                            scaling: scaling
                        )
                    }
                } catch is CancellationError {
                    return
                } catch {
                    failures.append("The Keira Screen Saver handoff failed: \(error.localizedDescription)")
                    try? handoff.clear()
                }
            }

            let extensionIsAvailable = NativeWallpaperExtensionPublisher.isBundledAndSupported
            let actions = Self.systemIntegrationActions(
                syncSystemWallpaper: syncSystemWallpaper,
                syncScreenSaver: syncScreenSaver,
                extensionIsAvailable: extensionIsAvailable,
                preserveNativeDesktop: NativeWallpaperExtensionPublisher.shouldPreserveAnimatedDesktop,
                allowsStaticDesktopSynchronization: allowsStaticDesktopSynchronization
            )
            var nativeActivationRequired = false

            for action in actions {
                guard !Task.isCancelled,
                      self.systemIntegrationGeneration == generation,
                      self.appliedProjectID == project.id else { return }

                switch action {
                case .syncStaticDesktop:
                    do {
                        if let representativeImageURL {
                            try await synchronizer.sync(
                                imageURL: representativeImageURL,
                                scaling: scaling
                            )
                        } else {
                            representativeImageURL = try await synchronizer.sync(
                                project: integrationProject,
                                scaling: scaling
                            )
                        }
                    } catch is CancellationError {
                        return
                    } catch {
                        failures.append("The macOS wallpaper could not be synchronized: \(error.localizedDescription)")
                    }

                case .publishNative:
                    do {
                        if representativeImageURL == nil {
                            switch integrationProject.kind {
                            case .scene, .web:
                                representativeImageURL = try await synchronizer
                                    .representativeImageURL(for: integrationProject)
                            case .video:
                                // Prefer a native-resolution decoded frame (or
                                // authored full-quality preview) for catalog and
                                // playback fallback, but a playable video can
                                // still publish if frame extraction is unavailable.
                                representativeImageURL = try? await synchronizer
                                    .representativeImageURL(for: integrationProject)
                            case .image, .application, .unknown:
                                break
                            }
                        }
                        try Task.checkCancellation()
                        let result = try await nativePublisher.publish(
                            project: integrationProject,
                            representativeImageURL: representativeImageURL,
                            scaling: scaling,
                            presentation: self.presentation(for: project)
                        )
                        switch result.activation {
                        case .live:
                            if self.nativeWallpaperActivationPendingProjectID == project.id {
                                self.nativeWallpaperActivationPendingProjectID = nil
                            }
                        case .selected, .unconfirmed:
                            // A delayed host or an unavailable store during login
                            // is not evidence that the user needs to repeat setup.
                            self.nativeWallpaperActivationPendingProjectID = nil
                        case .activationRequired:
                            nativeActivationRequired = true
                            self.nativeWallpaperActivationPendingProjectID = project.id
                        }
                    } catch is CancellationError {
                        return
                    } catch {
                        failures.append("Native Lock Screen publishing failed; Keira Screen Saver remains available: \(error.localizedDescription)")
                    }
                }
            }

            guard !Task.isCancelled,
                  self.systemIntegrationGeneration == generation,
                  self.appliedProjectID == project.id else { return }
            if let localAerialVideoURL,
               self.cacheNetworkPreferences.automaticallyPrunesCache {
                await aerialMediaCache.prune(
                    preserving: [localAerialVideoURL],
                    maximumCacheByteCount: self.cacheNetworkPreferences.managedCacheBudget.byteCount
                )
            }
            if failures.isEmpty, nativeActivationRequired {
                self.applyLifecycle = .active(projectID: project.id)
                if !nativeActivationReminderWasAlreadyPending,
                   self.notice?.context != .nativeLockScreenSetup {
                    self.notice = UserNotice(
                        message: "Wallpaper is ready. macOS still needs the one-time Keira tile selection for animated Lock Screen playback.",
                        style: .warning,
                        context: .nativeLockScreenSetup
                    )
                }
            } else if failures.isEmpty {
                self.applyLifecycle = .active(projectID: project.id)
                if self.notice?.context == .nativeLockScreenSetup {
                    self.notice = nil
                }
            } else {
                let message = failures.joined(separator: " ")
                self.applyLifecycle = .failed(projectID: project.id, message: message)
                self.notice = UserNotice(message: message, style: .warning)
            }
        }
    }

    nonisolated static func replacingEntryURL(
        in project: WallpaperProject,
        with entryURL: URL
    ) -> WallpaperProject {
        WallpaperProject(
            id: project.id,
            directoryURL: project.directoryURL,
            title: project.title,
            description: project.description,
            kind: project.kind,
            entryURL: entryURL,
            previewURL: project.previewURL,
            workshopID: project.workshopID,
            properties: project.properties,
            fileSize: project.fileSize,
            contentRating: project.contentRating,
            tags: project.tags,
            supportsAudioResponse: project.supportsAudioResponse,
            sourceHint: project.sourceHint
        )
    }

    private func invalidateSystemIntegrationUpdate() {
        systemIntegrationGeneration = UUID()
        systemIntegrationTask?.cancel()
        systemIntegrationTask = nil
    }

    private func schedulePropertyPersistence() {
        propertyPersistenceTask?.cancel()
        propertyPersistenceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            self.propertyPersistenceTask = nil
            self.propertyWriteQueue.async { [persistence = self.propertyPersistence, values = self.propertyOverrides] in
                Self.saveProperties(values, to: persistence)
            }
        }
    }

    nonisolated private static func saveProperties(
        _ values: [String: [String: JSONValue]], to persistence: WallpaperPropertyPersistence
    ) {
        do {
            try persistence.save(values)
        } catch {
            logger.error("Could not save wallpaper properties: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Drain any in-flight atomic write before committing a newer pending edit.
    func flushPropertyPersistence() {
        let pending = propertyPersistenceTask != nil
        propertyPersistenceTask?.cancel()
        propertyPersistenceTask = nil
        propertyWriteQueue.sync {
            if pending { Self.saveProperties(propertyOverrides, to: propertyPersistence) }
        }
    }

    private func schedulePresentationPersistence() {
        presentationPersistenceTask?.cancel()
        let values = presentationValues
        let persistence = presentationPersistence
        presentationPersistenceTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(400))
                try await Task.detached(priority: .utility) {
                    try persistence.save(values)
                }.value
            } catch {
                return
            }
        }
    }

    private func scheduleApplicationRulesPersistence() {
        applicationRulesPersistenceTask?.cancel()
        let ruleSet = applicationRules
        let persistence = applicationRulesPersistence
        applicationRulesPersistenceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(400))
                try await Task.detached(priority: .utility) {
                    try persistence.save(ruleSet)
                }.value
                guard !Task.isCancelled else { return }
                self?.applicationRulesMessage = nil
            } catch is CancellationError {
                return
            } catch {
                self?.applicationRulesMessage = error.localizedDescription
                self?.applicationRulesAreEditable = false
            }
        }
    }

    func chooseSceneAssetsDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Choose Wallpaper Engine's assets folder"
        panel.message = "Select steamapps/common/wallpaper_engine/assets."
        panel.prompt = "Choose Assets"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.sceneAssetsDirectoryPath = url.standardizedFileURL.path
        refreshSceneRuntimeAvailability()
    }

    func clearSceneAssetsSelection() {
        settings.sceneAssetsDirectoryPath = ""
        refreshSceneRuntimeAvailability()
    }

    func revealSceneRuntimeLog() {
        let paths = KeiraFileSystemPaths.current
        let resourceKeys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]
        let recentLogURL = (try? FileManager.default.contentsOfDirectory(
            at: paths.sceneRuntimeLogsDirectory,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ))?
            .filter { url in
                guard url.lastPathComponent.hasPrefix("scene-runtime-"),
                      url.pathExtension == "log",
                      let values = try? url.resourceValues(forKeys: resourceKeys) else {
                    return false
                }
                return values.isRegularFile == true && values.isSymbolicLink != true
            }
            .max { lhs, rhs in
                let left = try? lhs.resourceValues(forKeys: resourceKeys)
                    .contentModificationDate
                let right = try? rhs.resourceValues(forKeys: resourceKeys)
                    .contentModificationDate
                return (left ?? .distantPast) < (right ?? .distantPast)
            }
        let legacyLogURL = paths.sceneLogURL
        let selectionURL = recentLogURL
            ?? (FileManager.default.fileExists(atPath: legacyLogURL.path)
                ? legacyLogURL
                : paths.sceneRuntimeLogsDirectory)
        NSWorkspace.shared.activateFileViewerSelecting([selectionURL])
    }

    func reveal(_ project: WallpaperProject) {
        NSWorkspace.shared.activateFileViewerSelecting([project.directoryURL])
    }

    func copyWallpaperTitle(_ title: String) {
        copyToPasteboard(title, confirmation: "Wallpaper title copied.")
    }

    func copyIdentifier(for project: WallpaperProject) {
        copyToPasteboard(project.id, confirmation: "Wallpaper identifier copied.")
    }

    func copyPath(for project: WallpaperProject) {
        copyToPasteboard(project.directoryURL.path, confirmation: "Wallpaper path copied.")
    }

    func openWorkshop(for project: WallpaperProject? = nil) {
        let url: URL?
        if let workshopID = project?.workshopID {
            url = URL(string: "https://steamcommunity.com/sharedfiles/filedetails/?id=\(workshopID)")
        } else {
            url = URL(string: "https://steamcommunity.com/app/431960/workshop/")
        }
        if let url { NSWorkspace.shared.open(url) }
    }

    private func copyToPasteboard(_ value: String, confirmation: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(value, forType: .string) {
            notice = UserNotice(message: confirmation, style: .success)
        } else {
            notice = UserNotice(message: "The value could not be copied.", style: .error)
        }
    }

    func unpackScene(_ project: WallpaperProject) {
        guard project.kind == .scene else { return }
        let packageURL = project.scenePackageURL
        guard let packageURL, FileManager.default.fileExists(atPath: packageURL.path) else {
            notice = UserNotice(message: "No Scene package selected by project.json was found.", style: .error)
            return
        }

        let panel = NSSavePanel()
        panel.title = "Unpack Scene Package"
        panel.message = "Choose a new folder for the unpacked Scene files."
        panel.prompt = "Unpack"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(project.title) Unpacked"
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }

        isUnpacking = true
        Task {
            do {
                let count = try await Task.detached(priority: .utility) {
                    try ScenePackageExtractor().extract(
                        packageURL: packageURL,
                        to: destinationURL,
                        overwrite: false
                    ).count
                }.value
                isUnpacking = false
                notice = UserNotice(message: "Unpacked \(count) Scene files.", style: .success)
                NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            } catch {
                isUnpacking = false
                notice = UserNotice(message: error.localizedDescription, style: .error)
            }
        }
    }

    func dismissNotice() {
        notice = nil
    }

    func presentNotice(_ value: UserNotice) {
        notice = value
    }

    func replacePlaylistSnapshot(_ value: PlaylistLibrarySnapshot) {
        playlistSnapshot = value
        if let selectedLibraryPlaylistID,
           !value.playlists.contains(where: { $0.id == selectedLibraryPlaylistID }) {
            self.selectedLibraryPlaylistID = nil
        } else if selectedLibraryPlaylistID != nil {
            rebuildVisibleProjects()
        }
    }

    /// Selects a playlist as a library category without starting playback.
    /// Playback and browsing remain independent, matching Finder-style source
    /// lists where selecting a collection does not perform an action on it.
    func selectLibraryPlaylist(_ playlistID: UUID) {
        guard playlistSnapshot.playlists.contains(where: { $0.id == playlistID }) else { return }
        if libraryFilter != .all {
            libraryFilter = .all
        }
        selectedLibraryPlaylistID = playlistID
    }

    private func scheduleNoticeDismissal() {
        noticeDismissalTask?.cancel()
        guard let notice, let delay = notice.automaticDismissalDelay else { return }
        noticeDismissalTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
                guard self?.notice == notice else { return }
                self?.notice = nil
            } catch {
                return
            }
        }
    }

    private func restoreWallpaperIfNeeded() {
        guard !hasAttemptedRestore, appliedProjectID == nil, applyLifecycle == .idle else { return }
        guard let project = rememberedProject() else { return }
        hasAttemptedRestore = true
        if settings.lastAppliedProjectID == nil {
            settings.lastAppliedProjectID = project.id
        }
        selectRestoredProject(project)
        seedDefaultPropertyValuesIfNeeded(for: project)
        apply(project: project, remember: false)
    }

    private func scheduleStartupWallpaperRestore() {
        guard !hasAttemptedRestore,
              let path = settings.lastAppliedDirectoryPath else { return }
        let rememberedProjectID = settings.lastAppliedProjectID
        if rememberedProjectID?.hasPrefix("macos:") == true
            || rememberedProjectID?.hasPrefix("macos-aerial:") == true {
            // Apple projects do not have project.json manifests and many share
            // one directory. The full catalog scan restores their exact stable
            // ID instead of parsing or guessing from that ambiguous path.
            return
        }

        hasAttemptedRestore = true
        let directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        let loader = startupProjectLoader
        let readiness = startupReadiness
        let restoreStartedAt = ContinuousClock.now

        startupRestoreTask = Task { [weak self] in
            let parseResult = await Task.detached(priority: .userInitiated) {
                do {
                    return StartupProjectParseResult.success(try loader(directoryURL))
                } catch {
                    return StartupProjectParseResult.failure(error.localizedDescription)
                }
            }.value

            guard let self, !Task.isCancelled,
                  self.settings.lastAppliedDirectoryPath == path,
                  self.settings.lastAppliedProjectID == rememberedProjectID else { return }

            switch parseResult {
            case .success(let project):
                guard self.isContentVisible(project) else {
                    self.settings.lastAppliedProjectID = nil
                    self.settings.lastAppliedDirectoryPath = nil
                    return
                }
                guard project.canApply else {
                    self.hasAttemptedRestore = false
                    self.restoreWallpaperIfNeeded()
                    return
                }

                await readiness()
                guard !Task.isCancelled,
                      self.settings.lastAppliedDirectoryPath == path,
                      self.settings.lastAppliedProjectID == rememberedProjectID,
                      self.applyLifecycle == .idle,
                      self.appliedProjectID == nil else { return }

                self.selectRestoredProject(project)
                self.seedDefaultPropertyValuesIfNeeded(for: project)
                if self.settings.lastAppliedProjectID == nil {
                    self.settings.lastAppliedProjectID = project.id
                }
                Self.logger.info(
                    "Startup wallpaper ready after \(restoreStartedAt.duration(to: .now).description, privacy: .public); project=\(project.id, privacy: .private(mask: .hash))"
                )
                self.apply(project: project, remember: false)

            case .failure(let message):
                Self.logger.warning(
                    "Startup wallpaper parse failed: \(message, privacy: .public)"
                )
                self.hasAttemptedRestore = false
                self.restoreWallpaperIfNeeded()
            }
        }
    }

    /// Startup restoration owns the initial primary selection. Assigning the
    /// IDs directly avoids re-applying through the user's select-to-apply
    /// preference, and lets the later full scan retain this item instead of
    /// defaulting to the first visible wallpaper.
    private func selectRestoredProject(_ project: WallpaperProject) {
        selectedProjectIDs = [project.id]
        selectedProjectID = project.id
        selectionAnchorProjectID = project.id
    }

    /// The bootstrap parser can finish before or after the full scan. Resolve
    /// the remembered directory back to the library's canonical project once,
    /// after the scan has had a chance to assign its stable identifier and
    /// apply the default facets.
    private func reconcileStartupSelectionWithLibraryIfNeeded() {
        guard needsStartupSelectionReconciliation else { return }
        guard let path = settings.lastAppliedDirectoryPath else {
            needsStartupSelectionReconciliation = false
            return
        }
        let project = if let projectID = settings.lastAppliedProjectID {
            projects.first(where: { $0.id == projectID })
        } else {
            projects.first(where: { $0.directoryURL.path == path })
        }
        guard let project else { return }
        guard isContentVisible(project) else {
            settings.lastAppliedProjectID = nil
            settings.lastAppliedDirectoryPath = nil
            selectedProjectIDs.remove(project.id)
            if selectedProjectID == project.id {
                selectedProjectID = nil
            }
            needsStartupSelectionReconciliation = false
            return
        }
        selectRestoredProject(project)
        needsStartupSelectionReconciliation = false
    }

    /// Stable IDs disambiguate Apple catalog entries that intentionally share
    /// one system resources directory. The path remains as a migration fallback
    /// for settings written before project IDs were persisted.
    private func rememberedProject() -> WallpaperProject? {
        if let projectID = settings.lastAppliedProjectID {
            return projects.first(where: { $0.id == projectID && isContentVisible($0) })
        }
        guard let path = settings.lastAppliedDirectoryPath else { return nil }
        return projects.first {
            $0.directoryURL.path == path && isContentVisible($0)
        }
    }

    private func seedDefaultPropertyValuesIfNeeded(for project: WallpaperProject) {
        reconcileProperties(for: [project], defaults: [project.id: Self.defaultPropertyValues(for: project)])
    }

    private func reconcileProperties(
        for projects: [WallpaperProject], defaults: [String: [String: JSONValue]]
    ) {
        // Merge on the main actor so an edit made during a scan is retained.
        var merged = propertyValues
        var normalized = false
        for project in projects {
            let id = project.id
            var values = defaults[id] ?? [:]
            if let stored = propertyOverrides[id] {
                // Legacy snapshots included every default. A differing value
                // might be an explicit choice and must survive the upgrade.
                let known = Set(project.properties.lazy.filter { !$0.kind.isLayout }.map(\.id))
                let choices = stored.filter { known.contains($0.key) && values[$0.key] != $0.value }
                if choices.isEmpty || choices != stored {
                    propertyOverrides[id] = choices.isEmpty ? nil : choices
                    normalized = true
                }
                values.merge(choices) { _, chosen in chosen }
            }
            merged[id] = values
        }
        if merged != propertyValues { propertyValues = merged }
        if normalized { schedulePropertyPersistence() }
    }

    nonisolated private static func defaultValue(for property: WallpaperProperty) -> JSONValue? {
        // A manifest path is never a user selection.
        switch property.kind {
        case .file, .directory, .texture: return .string("")
        default: return property.value
        }
    }

    nonisolated private static func defaultPropertyValues(
        for project: WallpaperProject
    ) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: project.properties.compactMap { property in
            defaultValue(for: property).map { (property.id, $0) }
        })
    }

    nonisolated private static func previewFingerprint(
        for project: WallpaperProject
    ) -> LibraryPreviewFingerprint {
        let sourceURL = project.previewURL
            ?? project.entryURL
            ?? project.scenePackageURL
        guard let sourceURL else {
            return LibraryPreviewFingerprint(
                sourcePath: nil,
                projectKind: project.kind,
                modificationDate: nil,
                fileSize: nil,
                fileNumber: nil
            )
        }

        let standardizedURL = sourceURL.standardizedFileURL
        let attributes = try? FileManager.default.attributesOfItem(atPath: standardizedURL.path)
        return LibraryPreviewFingerprint(
            sourcePath: standardizedURL.path,
            projectKind: project.kind,
            modificationDate: attributes?[.modificationDate] as? Date,
            fileSize: (attributes?[.size] as? NSNumber)?.uint64Value,
            fileNumber: (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        )
    }

    func refreshPowerBeforePlayback() {
        if !policyMonitor.isRunning { policyMonitor.refreshPowerState() }
    }

    func startMonitoringPlayback() {
        policyMonitor.start()
        enforceCurrentPolicy()
    }

    private func enforceCurrentPolicy() {
        if !canPrepareScene { preparationWorker?.cancel() }
        let motionMode = policyMonitor.state.isScreenLocked
            ? settings.lockScreenWallpaperMotion
            : settings.desktopWallpaperMotion
        let respectsSystemReduceMotion = settings.respectsSystemReduceMotion
        let reduceMotionEnabled = systemReduceMotionEnabled
        let resolveAction: (PlaybackPolicyAction) -> PlaybackPolicyAction = {
            MotionPreferenceResolver.desktopPlaybackAction(
                $0,
                mode: motionMode,
                respectsSystemReduceMotion: respectsSystemReduceMotion,
                systemReduceMotionEnabled: reduceMotionEnabled
            )
        }
        let decision = policyMonitor.decision
        desktopController.applyPlaybackPolicy(
            summaryAction: resolveAction(decision.action),
            defaultAction: resolveAction(decision.defaultAction),
            displayActions: decision.displayActions.mapValues(resolveAction),
            batteryRenderLimits: decision.batteryRenderLimits,
            isScreenLocked: decision.isScreenLocked
        )
        sceneRuntime.applyPlaybackPolicy(
            summaryAction: resolveAction(decision.action),
            defaultAction: resolveAction(decision.defaultAction),
            displayActions: decision.displayActions.mapValues(resolveAction),
            batteryRenderLimits: decision.batteryRenderLimits,
            isScreenLocked: decision.isScreenLocked
        )
    }

    private func publishNativePlaybackPreferences() {
        let publisher = nativeWallpaperPublisher
        let desktopAllowsMotion = desktopWallpaperAllowsMotion
        let lockScreenAllowsMotion = lockScreenWallpaperAllowsMotion
        let decision = policyMonitor.decision
        let desktopOccluded = NSScreen.screens.first?.directDisplayID.map {
            decision.isCoveredByAnotherApplication(displayID: $0)
        } ?? decision.isAnotherApplicationVisible
        let pauseWhenOccluded = switch settings.visibleApplicationBehavior {
        case .pause, .stopAndRelease: true
        case .keepRunning, .mute: false
        }
        Task {
            try? await publisher.updateMotionPreferences(
                desktopAllowsMotion: desktopAllowsMotion,
                lockScreenAllowsMotion: lockScreenAllowsMotion,
                pauseWhenOccluded: pauseWhenOccluded,
                desktopOccluded: desktopOccluded && !decision.isForced
            )
        }
    }

    private var desktopWallpaperAllowsMotion: Bool {
        MotionPreferenceResolver.allowsMotion(
            mode: settings.desktopWallpaperMotion,
            respectsSystemReduceMotion: settings.respectsSystemReduceMotion,
            systemReduceMotionEnabled: systemReduceMotionEnabled
        )
    }

    private var lockScreenWallpaperAllowsMotion: Bool {
        MotionPreferenceResolver.allowsMotion(
            mode: settings.lockScreenWallpaperMotion,
            respectsSystemReduceMotion: settings.respectsSystemReduceMotion,
            systemReduceMotionEnabled: systemReduceMotionEnabled
        )
    }

    private func startRefreshLoop() {
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    // Downloaded Workshop state does not need foreground-rate
                    // polling. One low-priority check per minute keeps the
                    // library responsive while allowing the CPU and disk to idle.
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                guard let self else { return }
                if self.settings.automaticallyRefresh {
                    self.refresh()
                }
            }
        }
    }

    private static func description(for progress: CompanionSyncProgress) -> String {
        switch progress.phase {
        case .fetchingManifest:
            "Reading the Windows Steam library…"
        case .downloading:
            if let itemID = progress.itemID {
                "Copying Workshop item \(itemID)…"
            } else {
                "Copying Workshop wallpapers…"
            }
        case .verifyingManifest:
            "Verifying that Steam files stayed unchanged…"
        case .installing:
            "Installing the verified local copy…"
        case .complete:
            "Workshop sync completed."
        }
    }

    private static var installedScreenSaverURL: URL {
        KeiraFileSystemPaths.current.installedScreenSaverURL
    }

}
