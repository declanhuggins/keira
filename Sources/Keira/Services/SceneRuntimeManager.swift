import Darwin
import AppKit
import Foundation
import ImageIO
import OSLog

enum SceneRuntimeError: LocalizedError, Equatable {
    case runtimeNotFound
    case invalidRuntime(String)
    case assetsNotFound
    case invalidAssets(String)
    case invalidProject(String)
    case launchFailed(String)
    case providerRejected(String)
    case providerReadinessTimedOut
    case providerTerminationTimedOut

    var errorDescription: String? {
        switch self {
        case .runtimeNotFound:
            "Keira's built-in Scene renderer is missing or damaged. Reinstall Keira."
        case .invalidRuntime(let path):
            "Keira's Scene renderer is not an executable app: \(path)"
        case .assetsNotFound:
            "This renderer requires Wallpaper Engine’s shared assets. Install them or choose an assets folder in Settings → Scene Wallpapers."
        case .invalidAssets(let path):
            "The selected folder does not contain Wallpaper Engine Scene assets: \(path)"
        case .invalidProject(let reason):
            "This Scene project cannot be loaded safely: \(reason)"
        case .launchFailed(let reason):
            "The Scene runtime could not start: \(reason)"
        case .providerRejected(let reason):
            if reason.hasPrefix("Missing scene resource ") {
                "\(reason) Check that the project is complete. For Wallpaper Engine assets, go to Settings → Scene Wallpapers."
            } else {
                "The Scene runtime could not load this wallpaper: \(reason)"
            }
        case .providerReadinessTimedOut:
            "Keira's Scene renderer did not report a ready frame. Restart Keira and try again."
        case .providerTerminationTimedOut:
            "The previous Scene renderer is still shutting down. Keira left it alone to protect macOS's graphics driver; try again in a moment."
        }
    }
}

struct SceneRuntimeAvailability: Equatable, Sendable {
    let runtimeApplicationURL: URL?
    let assetsDirectoryURL: URL?
    let rendererComponent: SceneRendererComponentManifest?
    let runtimeRejectionReason: SceneRuntimeRejectionReason?

    let supportsStandaloneScenes: Bool

    var setupError: SceneRuntimeError? {
        guard runtimeApplicationURL != nil else { return .runtimeNotFound }
        return assetsDirectoryURL == nil && !supportsStandaloneScenes ? .assetsNotFound : nil
    }

    var isReady: Bool { setupError == nil }
}

enum SceneRuntimeRejectionReason: Equatable, Sendable {
    case invalidRendererComponentManifest
}

/// Prevents a live-but-unresponsive native wallpaper host from adding the same
/// timeout and provider relaunch to every Scene apply in one Keira session.
/// A new manager (normally a new app launch) probes the native route again, so
/// repairing or restarting WallpaperAgent does not disable it permanently.
struct SceneNativeRouteRetryPolicy: Equatable, Sendable {
    private(set) var didTimeOutInCurrentSession = false

    var permitsNativeRoute: Bool { !didTimeOutInCurrentSession }

    mutating func recordAttachmentTimeout() {
        didTimeOutInCurrentSession = true
    }
}

/// The built-in renderer resolves project-local files first and uses the
/// owner's Wallpaper Engine assets when available. Older providers still
/// require an explicit shared asset root.
struct SceneRuntimeLocator {
    static let supportedProtocolVersion = 1
    static let protocolMarkerName = "KeiraSceneProviderProtocolVersion"
    private let fileManager: FileManager
    private let homeDirectory: URL
    private let applicationBundleURL: URL?

    init(
        fileManager: FileManager = .default,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationBundleURL: URL? = Bundle.main.bundleURL
    ) {
        self.fileManager = fileManager
        self.homeDirectory = homeDirectory
        self.applicationBundleURL = applicationBundleURL
    }

    var fileSystemPaths: KeiraFileSystemPaths {
        KeiraFileSystemPaths(homeDirectory: homeDirectory)
    }

    func availability(
        runtimePath: String,
        assetsPath: String,
        customLibraryRoots: [URL]
    ) -> SceneRuntimeAvailability {
        let runtimeCandidates = runtimeApplicationCandidates(explicitPath: runtimePath)
        let runtimeApplicationURL = runtimeCandidates.lazy.compactMap(validRuntimeApplication).first
        let runtimeRejectionReason: SceneRuntimeRejectionReason? = if runtimeApplicationURL == nil,
                                                                     runtimeCandidates.contains(
                                                                         where: hasInvalidRendererComponentManifest
                                                                     ) {
            .invalidRendererComponentManifest
        } else {
            nil
        }
        let component = runtimeApplicationURL.flatMap(rendererComponentManifest)
        let standalone = component?.isNativeCandidate == true &&
            runtimeApplicationURL.map(isBundledHelper) == true
        return SceneRuntimeAvailability(
            runtimeApplicationURL: runtimeApplicationURL,
            assetsDirectoryURL: resolveAssetsDirectory(
                explicitPath: assetsPath,
                customLibraryRoots: customLibraryRoots
            ),
            rendererComponent: component,
            runtimeRejectionReason: runtimeRejectionReason,
            supportsStandaloneScenes: standalone
        )
    }

    // Metadata alone cannot opt an external provider into the bundled contract.
    private func isBundledHelper(_ runtimeURL: URL) -> Bool {
        guard let applicationBundleURL,
              let executable = executableURL(for: runtimeURL) else { return false }
        let bundled = applicationBundleURL.standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent("Contents/Helpers/KeiraSceneRenderer.app")
        return runtimeURL.path == bundled.path && executable.path.hasPrefix(bundled.path + "/")
    }

    func resolveRuntimeApplication(explicitPath: String) -> URL? {
        runtimeApplicationCandidates(explicitPath: explicitPath)
            .lazy
            .compactMap(validRuntimeApplication)
            .first
    }

    private func runtimeApplicationCandidates(explicitPath: String) -> [URL] {
        var candidates: [URL] = []
        let environment = ProcessInfo.processInfo.environment
        let allowsExternalOverride = environment["KEIRA_ALLOW_EXTERNAL_SCENE_RUNTIME"] == "1"
        let appendExternalOverrides = {
            let trimmedPath = explicitPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedPath.isEmpty {
                candidates.append(
                    URL(fileURLWithPath: NSString(string: trimmedPath).expandingTildeInPath)
                )
            }
            if let environmentPath = environment["KEIRA_SCENE_RUNTIME_PATH"],
               !environmentPath.isEmpty {
                candidates.append(
                    URL(fileURLWithPath: NSString(string: environmentPath).expandingTildeInPath)
                )
            }
        }
        if allowsExternalOverride {
            appendExternalOverrides()
        }
        if let applicationBundleURL {
            candidates.append(
                applicationBundleURL
                    .appendingPathComponent("Contents/Helpers", isDirectory: true)
                    .appendingPathComponent("KeiraSceneRenderer.app", isDirectory: true)
            )
        }
        if !allowsExternalOverride {
            appendExternalOverrides()
        }
        for name in ["KeiraSceneRenderer.app", "KEIRASceneRenderer.app"] {
            candidates.append(fileSystemPaths.sceneRuntimeDirectory.appendingPathComponent(name, isDirectory: true))
        }
        return candidates
    }

    func resolveAssetsDirectory(explicitPath: String, customLibraryRoots: [URL]) -> URL? {
        var candidates: [URL] = []
        let trimmedPath = explicitPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPath.isEmpty {
            candidates.append(URL(fileURLWithPath: NSString(string: trimmedPath).expandingTildeInPath))
        }

        let defaultSteamRoot = homeDirectory
            .appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
        candidates.append(
            defaultSteamRoot.appendingPathComponent(
                "steamapps/common/wallpaper_engine/assets",
                isDirectory: true
            )
        )

        // Avoid probing every mounted library on the main actor for each switch.
        if let assets = candidates.lazy.compactMap(validAssetsDirectory).first { return assets }
        candidates.removeAll()
        let contentDirectories = SteamLibraryLocator(defaultSteamRoot: defaultSteamRoot)
            .discoverWorkshopContentDirectories(customRoots: customLibraryRoots)
        for contentDirectory in contentDirectories {
            let steamAppsDirectory = contentDirectory
                .deletingLastPathComponent() // content
                .deletingLastPathComponent() // workshop
                .deletingLastPathComponent() // steamapps
            candidates.append(
                steamAppsDirectory.appendingPathComponent(
                    "common/wallpaper_engine/assets",
                    isDirectory: true
                )
            )
        }

        return candidates.lazy.compactMap(validAssetsDirectory).first
    }

    func executableURL(for applicationURL: URL) -> URL? {
        let canonicalURL = applicationURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: canonicalURL.path, isDirectory: &isDirectory) else {
            return nil
        }

        if !isDirectory.boolValue {
            return fileManager.isExecutableFile(atPath: canonicalURL.path) ? canonicalURL : nil
        }

        let bundle = Bundle(url: canonicalURL)
        if let executableURL = bundle?.executableURL,
           fileManager.isExecutableFile(atPath: executableURL.path) {
            return executableURL.standardizedFileURL.resolvingSymlinksInPath()
        }

        for name in ["KeiraSceneRenderer", "KEIRASceneRenderer"] {
            let conventionalURL = canonicalURL.appendingPathComponent("Contents/MacOS/\(name)", isDirectory: false)
            if fileManager.isExecutableFile(atPath: conventionalURL.path) {
                return conventionalURL.standardizedFileURL.resolvingSymlinksInPath()
            }
        }
        return nil
    }

    private func validRuntimeApplication(_ candidate: URL) -> URL? {
        guard let applicationURL = protocolCompatibleRuntimeApplication(candidate) else {
            return nil
        }
        let componentManifestURL = manifestLocation(in: applicationURL)
        if fileManager.fileExists(atPath: componentManifestURL.path),
           rendererComponentManifest(for: applicationURL) == nil {
            // A provider that declares renderer build metadata must carry a
            // bounded, structurally supported manifest. Providers that predate
            // the optional manifest continue to use protocol v1.
            return nil
        }
        return applicationURL
    }

    private func protocolCompatibleRuntimeApplication(_ candidate: URL) -> URL? {
        guard executableURL(for: candidate) != nil else { return nil }
        let canonicalURL = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let applicationURL: URL
        if canonicalURL.pathExtension.lowercased() == "app" {
            applicationURL = canonicalURL
        } else {
            let contentsURL = canonicalURL.deletingLastPathComponent().deletingLastPathComponent()
            applicationURL = contentsURL.deletingLastPathComponent()
        }
        let resourcesURL = applicationURL
            .appendingPathComponent("Contents/Resources", isDirectory: true)
        let currentMarker = resourcesURL.appendingPathComponent(Self.protocolMarkerName)
        // The external provider still ships the original protocol-v1 filename.
        let markerURL = fileManager.fileExists(atPath: currentMarker.path)
            ? currentMarker : resourcesURL.appendingPathComponent("KEIRASceneProviderProtocolVersion")
        guard let marker = try? String(contentsOf: markerURL, encoding: .utf8),
              Int(marker.trimmingCharacters(in: .whitespacesAndNewlines))
                == Self.supportedProtocolVersion else {
            return nil
        }
        return applicationURL
    }

    private func hasInvalidRendererComponentManifest(_ candidate: URL) -> Bool {
        guard let applicationURL = protocolCompatibleRuntimeApplication(candidate) else {
            return false
        }
        let componentManifestURL = manifestLocation(in: applicationURL)
        return fileManager.fileExists(atPath: componentManifestURL.path)
            && rendererComponentManifest(for: applicationURL) == nil
    }

    // A legacy manifest must still pass validation on case-sensitive filesystems.
    private func manifestLocation(in applicationURL: URL) -> URL {
        let resources = applicationURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let current = resources.appendingPathComponent(SceneRendererComponentManifest.resourceName)
        return fileManager.fileExists(atPath: current.path)
            ? current : resources.appendingPathComponent("KEIRASceneRenderer.json")
    }

    func rendererComponentManifest(for applicationURL: URL) -> SceneRendererComponentManifest? {
        let manifestURL = manifestLocation(in: applicationURL)
        guard let attributes = try? fileManager.attributesOfItem(atPath: manifestURL.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let byteCount = (attributes[.size] as? NSNumber)?.intValue,
              byteCount > 0,
              byteCount <= 64 * 1024,
              let data = try? Data(contentsOf: manifestURL, options: [.mappedIfSafe]),
              let manifest = try? JSONDecoder().decode(
                  SceneRendererComponentManifest.self,
                  from: data
              ),
              manifest.isSupported else {
            return nil
        }
        return manifest
    }

    private func validAssetsDirectory(_ candidate: URL) -> URL? {
        let canonicalURL = candidate.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: canonicalURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fileManager.fileExists(
                  atPath: canonicalURL.appendingPathComponent("materials", isDirectory: true).path
              ),
              fileManager.fileExists(
                  atPath: canonicalURL.appendingPathComponent("shaders", isDirectory: true).path
              ) else {
            return nil
        }
        return canonicalURL
    }
}

@MainActor
final class SceneRuntimeManager {
    static let liveUserPropertiesCapability = "live-user-properties-v1"
    static let liveMutedCapability = "live-muted-v1"
    static let liveProjectSwitchCapability = "live-project-switch-v1"
    static let livePresentationCapability = "live-presentation-v1"
    static let switchPresentationCapability = "switch-presentation-v1"
    static let projectSwitchReadinessPollIntervalMilliseconds = 20
    static let initialReadinessPollIntervalMilliseconds = 25
    /// Cold launches must load the package, compile the authored shader graph,
    /// render a display-sized frame, and export the bounded fallback snapshot
    /// before protocol readiness. Complex Scenes can legitimately exceed the
    /// warm provider-switch budget on their first launch.
    static let initialReadinessTimeoutMilliseconds = 120_000
    /// A warm in-process switch reuses the initialized renderer and shader
    /// caches, so it retains a shorter independent deadline.
    static let providerReadinessTimeoutMilliseconds = 30_000
    /// The extension is already live and the provider has already presented a
    /// complete frame when this wait starts. Keep this distinct from the longer
    /// native-host launch/acquisition deadline: an exact session that has not
    /// appeared after two seconds is unhealthy and should fall back promptly.
    static let nativeHostAttachmentTimeoutMilliseconds = 2_000
    static let nativeHostAttachmentPollIntervalMilliseconds = 25
    static let retainedProviderLogCount = 32
    private static let providerCommandMaxLineBytes = 1024 * 1024
    private static let providerCommandMaxProperties = 512
    private static let providerCommandMaxPropertyNameBytes = 512
    private static let providerCommandMaxPropertyValueBytes = 64 * 1024
    private static let providerCommandMaxPathBytes = 16 * 1024
    private static let providerCommandMaxRequestTokenBytes = 512
    private static let logger = Logger(subsystem: "com.keiraengine.keira", category: "SceneRuntime")
    private static var activeProviderLogPaths = Set<String>()
    // Core Audio can report the child before Launch Services has registered
    // its bundle, especially during a switch between two active wallpapers.
    private(set) static var activeProviderPIDs = Set<Int32>()

    private struct LaunchConfiguration {
        let executableURL: URL
        let workingDirectoryURL: URL
        let projectID: String
        let projectManifestURL: URL
        let volumeMuted: Bool
        let environment: [String: String]
        let statusFileURL: URL
        let statusToken: String
        let fallbackSnapshotURL: URL
        let logFileURL: URL
    }

    private(set) var previewSurfaceID: UInt32?

    private struct ProviderStatus: Decodable {
        let previewSurfaceID: UInt32?
        let status: String
        let message: String?
        let pid: Int32
        let token: String
        let protocolVersion: Int
        let capabilities: [String]?
        let requestToken: String?
    }

    private struct UserPropertiesCommand: Encodable {
        let command = "set-user-properties-v1"
        let properties: [String: String]
    }

    private struct MutedCommand: Encodable {
        let command = "set-muted-v1"
        let muted: Bool
    }

    private struct PresentationCommand: Encodable {
        let command = "set-presentation-v1"
        let outputScalingMode: Int
        let freeFraming: Bool
        let horizontalPosition: Double
        let verticalPosition: Double
        let zoom: Double
        let flippedHorizontally: Bool
        let imageFilter: String
        let imageFilterStrength: Double
        let tintHex: String
        let tintStrength: Double
        let brightness: Double
        let contrast: Double
        let saturation: Double
        let hueShift: Double
        let audioVolume: Double
        let playbackRate: Double
    }

    private struct NativeWallpaperSessionCommand: Encodable {
        let entryID: String
        let path: String
        let token: String
    }

    private struct ProjectSwitchCommand: Encodable {
        let command = "load-project-v1"
        let projectManifestPath: String
        let requestToken: String
        let properties: [String: String]
        let muted: Bool
        let outputScalingMode: Int
        let presentation: PresentationCommand?
        let nativeWallpaperSession: NativeWallpaperSessionCommand?
        let fallbackSnapshotPath: String?
    }

    private let locator: SceneRuntimeLocator
    private let fileManager: FileManager
    private let storagePaths: KeiraFileSystemPaths
    private var process: Process?
    private var logFileHandle: FileHandle?
    private var controlWriteHandle: FileHandle?
    private var activeLaunchConfiguration: LaunchConfiguration?
    private var desiredAction: PlaybackPolicyAction = .play
    private var lockRecovery: Task<Void, Never>?
    /// Advances for every public playback or mute intent. Apply stages its own
    /// temporary state without advancing this counter, allowing a rejected
    /// switch to roll back only when no newer caller intent would be lost.
    private var playbackIntentRevision: UInt64 = 0
    private var launchGeneration = UUID()
    private var isStoppingIntentionally = false
    private var pendingReadinessGeneration: UUID?
    private var pendingProjectSwitchRequestToken: String?
    /// Identifies the newest user-initiated apply independently of the child
    /// process generation. Several applies can intentionally share one warm
    /// provider generation, so process identity alone cannot tell whether an
    /// older suspended task still owns the right to terminate that provider.
    private var activeApplyOperationID = UUID()
    private var hasReadyConfiguration = false
    private var relaunchTask: Task<Void, Never>?
    private var relaunchOperationID = UUID()
    private var renderLimitsRefreshTask: Task<Void, Never>?
    private var launchedBatteryRenderLimits: BatteryRenderLimits?
    var batteryRenderLimits: BatteryRenderLimits?
    private var providerCapabilities = Set<String>()
    private let spectrumDelivery = SceneSpectrumDelivery()
    private let mediaDelivery = SceneMediaDelivery()
    var allowsMediaIntegration = false {
        didSet {
            if oldValue != allowsMediaIntegration { updateMediaDelivery() }
        }
    }
    private var pendingLiveUserProperties: [String: JSONValue]?
    private var livePropertyFlushTask: Task<Void, Never>?
    private var userRequestedMute = false
    // Managed separately from the user's preference so an unmute cannot
    // start an additional copy of the same soundtrack on another display.
    var suppressesSceneAudio = false
    private var nativeRouteRetryPolicy = SceneNativeRouteRetryPolicy()
    private var displayTopologyRevision: UInt64 = 0
    private var applicationTerminationObserver: NSObjectProtocol?

    /// Validated PNG bytes exported at the GPU-completed first-frame boundary
    /// for the most recent successful apply. WallpaperStore moves this into the
    /// stable per-project cache before publishing any system fallback.
    private var lastRenderedSnapshotData: Data?
    private var pendingSnapshot: Task<Data?, Never>?

    func renderedSnapshot(for projectID: String) async -> Data? {
        guard let current = activeLaunchConfiguration, current.projectID == projectID else { return nil }
        guard let pendingSnapshot else { return takeRenderedSnapshotData() }
        let result = await pendingSnapshot.value
        guard !Task.isCancelled, self.pendingSnapshot == pendingSnapshot,
              activeLaunchConfiguration?.fallbackSnapshotURL == current.fallbackSnapshotURL else { return nil }
        self.pendingSnapshot = nil
        return result
    }

    var onRuntimeFailure: ((Error) -> Void)?

    var isRunning: Bool {
        process?.isRunning == true && !isStoppingIntentionally
    }

    var configuredProjectID: String? { activeLaunchConfiguration?.projectID }

    var resourceSource: SceneResourceSource? {
        guard isRunning, hasReadyConfiguration, pendingReadinessGeneration == nil,
              pendingProjectSwitchRequestToken == nil,
              let projectID = configuredProjectID, let process else { return nil }
        return SceneResourceSource(
            projectID: projectID, processID: process.processIdentifier, operationID: activeApplyOperationID
        )
    }

    var permitsNativeSceneRoute: Bool {
        nativeRouteRetryPolicy.permitsNativeRoute
    }

    var hasNativeWallpaperSurface: Bool {
        activeLaunchConfiguration?.environment["KEIRA_NATIVE_WALLPAPER_SESSION_PATH"] != nil
    }

    /// A lock transition can race the last desktop pause or detach a surface
    /// after its original acknowledgement. Recover only the current native session.
    func reconcileLockPresentation(locked: Bool) {
        lockRecovery?.cancel()
        lockRecovery = nil
        guard locked, hasNativeWallpaperSurface, desiredAction == .play || desiredAction == .mute else { return }
        lockRecovery = Task { [weak self] in
            for delay in [700, 1500, 3000, 6000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, self.hasNativeWallpaperSurface,
                      self.desiredAction == .play || self.desiredAction == .mute else { return }
                guard self.isRunning, self.pendingReadinessGeneration == nil,
                      self.pendingProjectSwitchRequestToken == nil,
                      let environment = self.activeLaunchConfiguration?.environment,
                      let entry = environment["KEIRA_NATIVE_WALLPAPER_ENTRY_ID"],
                      let token = environment["KEIRA_NATIVE_WALLPAPER_SESSION_TOKEN"],
                      let pid = self.process?.processIdentifier else { continue }
                self.applyDesiredPlaybackAction()
                if NativeWallpaperExtensionPublisher.nativeHostAcknowledgesScene(
                    entryID: entry, sessionToken: token, providerPID: pid
                ) { return }
                NativeWallpaperExtensionPublisher.notifySceneSessionReady()
            }
        }
    }

    func displayTopologyDidChange() {
        displayTopologyRevision &+= 1
    }

    func takeRenderedSnapshotData() -> Data? {
        defer { lastRenderedSnapshotData = nil }
        return lastRenderedSnapshotData
    }

    var supportsLiveUserProperties: Bool {
        providerCapabilities.contains(Self.liveUserPropertiesCapability)
            && process?.isRunning == true
            && controlWriteHandle != nil
            && pendingProjectSwitchRequestToken == nil
    }

    private var supportsLiveMuted: Bool {
        providerCapabilities.contains(Self.liveMutedCapability)
            && process?.isRunning == true
            && controlWriteHandle != nil
            && pendingProjectSwitchRequestToken == nil
    }

    private var supportsLiveProjectSwitch: Bool {
        providerCapabilities.contains(Self.liveProjectSwitchCapability)
            && process?.isRunning == true
            && controlWriteHandle != nil
            && pendingReadinessGeneration == nil
            && pendingProjectSwitchRequestToken == nil
            && hasReadyConfiguration
    }

    init(
        locator: SceneRuntimeLocator = SceneRuntimeLocator(),
        fileManager: FileManager = .default,
        storagePaths: KeiraFileSystemPaths? = nil
    ) {
        self.locator = locator
        self.fileManager = fileManager
        self.storagePaths = storagePaths ?? locator.fileSystemPaths
        applicationTerminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopAndRelease()
            }
        }
    }

    func availability(
        runtimePath: String,
        assetsPath: String,
        customLibraryRoots: [URL]
    ) -> SceneRuntimeAvailability {
        locator.availability(
            runtimePath: runtimePath,
            assetsPath: assetsPath,
            customLibraryRoots: customLibraryRoots
        )
    }

    func apply(
        project: WallpaperProject,
        runtimePath: String,
        assetsPath: String,
        customLibraryRoots: [URL],
        frameRate: Int,
        quality: PlaybackQuality,
        sceneQualityOptions: SceneQualityOptions = SceneQualityOptions(),
        renderResolutionScale: RenderResolutionScale = .automatic,
        scaling: WallpaperScaling,
        muted: Bool,
        allowsInteraction: Bool,
        allowsAudioResponse: Bool,
        allowsSceneScripts: Bool,
        userProperties: [String: JSONValue],
        nativeWallpaperEntryID: String? = nil,
        displayIdentifier: String? = nil,
        presentation: WallpaperPresentation = .default,
        spansDisplays: Bool = false,
        renditionPixelSize: CGSize? = nil,
        previewSurface: Bool = false,
        previewPointer: Bool = false,
        preparingDesktopScene: Bool = false
    ) async throws {
        pendingSnapshot = nil
        lastRenderedSnapshotData = nil
        guard project.kind == .scene else {
            throw SceneRuntimeError.invalidProject("the project is not a Scene wallpaper")
        }

        let availability = availability(
            runtimePath: runtimePath,
            assetsPath: assetsPath,
            customLibraryRoots: customLibraryRoots
        )
        guard let applicationURL = availability.runtimeApplicationURL else {
            throw SceneRuntimeError.runtimeNotFound
        }
        guard let executableURL = locator.executableURL(for: applicationURL) else {
            throw SceneRuntimeError.invalidRuntime(applicationURL.path)
        }
        if let error = availability.setupError { throw error }
        let assetsDirectoryURL = availability.assetsDirectoryURL

        if preparingDesktopScene {
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/KeiraSceneRenderer.app")
            guard applicationURL.standardizedFileURL.path == bundled.path,
                  executableURL.resolvingSymlinksInPath().path.hasPrefix(bundled.path + "/"),
                  muted, !allowsInteraction, !allowsAudioResponse, !allowsSceneScripts else {
                throw SceneRuntimeError.invalidRuntime(applicationURL.path)
            }
        }
        let projectManifestURL = try validatedProjectManifest(for: project)
        let statusFileURL = try makeStatusFileURL()
        let statusToken = UUID().uuidString
        let fallbackSnapshotURL = try makeFallbackSnapshotFileURL()
        let logFileURL = try makeLogFileURL(launchIdentifier: statusToken)
        let playbackIntentRevisionAtApply = playbackIntentRevision
        let previousUserRequestedMute = userRequestedMute
        let previousDesiredAction = desiredAction
        userRequestedMute = muted
        previewSurfaceID = nil
        var environment = makeEnvironment(
            projectID: project.id,
            projectManifestURL: projectManifestURL,
            assetsDirectoryURL: assetsDirectoryURL,
            statusFileURL: statusFileURL,
            statusToken: statusToken,
            fallbackSnapshotURL: fallbackSnapshotURL,
            frameRate: frameRate,
            quality: quality,
            sceneQualityOptions: sceneQualityOptions,
            renderResolutionScale: renderResolutionScale,
            scaling: scaling,
            muted: muted,
            allowsInteraction: allowsInteraction,
            allowsAudioResponse: allowsAudioResponse,
            allowsSceneScripts: allowsSceneScripts,
            userProperties: userProperties,
            nativeWallpaperEntryID: nativeWallpaperEntryID,
            displayIdentifier: displayIdentifier,
            presentation: presentation,
            spansDisplays: spansDisplays,
            renditionPixelSize: renditionPixelSize,
            preparingDesktopScene: preparingDesktopScene
        )
        Self.configurePreview(surface: previewSurface, pointer: previewPointer, environment: &environment)
        if previewSurface {
            guard let size = renditionPixelSize, (320...1920).contains(size.width),
                  (320...1920).contains(size.height), muted, !allowsAudioResponse, !allowsInteraction,
                  !preparingDesktopScene else { throw SceneRuntimeError.invalidProject("invalid preview configuration") }
        }
        let configuration = LaunchConfiguration(
            executableURL: executableURL,
            // Never run from a user-supplied project directory.
            workingDirectoryURL: assetsDirectoryURL?.deletingLastPathComponent() ?? applicationURL,
            projectID: project.id,
            projectManifestURL: projectManifestURL,
            volumeMuted: presentation.audioVolume <= 0.001,
            environment: environment,
            statusFileURL: statusFileURL,
            statusToken: statusToken,
            fallbackSnapshotURL: fallbackSnapshotURL,
            logFileURL: logFileURL
        )
        let applyOperationID = UUID()
        activeApplyOperationID = applyOperationID

        if let runningConfiguration = activeLaunchConfiguration,
           canSwitchProjectInPlace(
               from: runningConfiguration,
               to: configuration
           ) {
            let switchConfiguration = configurationForPersistentProcess(
                configuration,
                retainingStatusFrom: runningConfiguration
            )
            let generation = launchGeneration
            var ownedGeneration = generation
            let requestToken = UUID().uuidString
            if desiredAction != .mute { desiredAction = .play }
            // A paused provider cannot present the replacement's first frame,
            // which is the commit boundary for the switch acknowledgement.
            if let process, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGUSR2)
            }
            pendingProjectSwitchRequestToken = requestToken
            spectrumDelivery.stop()
            mediaDelivery.stop()
            do {
                resetFallbackSnapshot(at: switchConfiguration.fallbackSnapshotURL)
                var framing = presentation
                framing.scaling = scaling
                let sendsFramingWithSwitch = providerCapabilities.contains(Self.switchPresentationCapability)
                try writeProjectSwitchCommand(
                    configuration: switchConfiguration,
                    requestToken: requestToken,
                    userProperties: userProperties,
                    muted: muted || switchConfiguration.volumeMuted || suppressesSceneAudio || desiredAction == .mute,
                    presentation: sendsFramingWithSwitch ? Self.presentationCommand(framing) : nil
                )
                try await waitForProjectSwitchReadiness(
                    configuration: switchConfiguration,
                    generation: generation,
                    requestToken: requestToken
                )
                consumeFallbackSnapshot(from: switchConfiguration)
                pendingProjectSwitchRequestToken = nil
                activeLaunchConfiguration = switchConfiguration
                hasReadyConfiguration = true
                // Older helpers only accept framing as a separate live command.
                if !sendsFramingWithSwitch && providerCapabilities.contains(Self.livePresentationCapability) {
                    applyPresentation(framing)
                }

                let nativeHostAttached = await attachNativeWallpaperHostIfNeeded(
                    configuration: switchConfiguration,
                    generation: generation
                )
                try Task.checkCancellation()
                guard activeApplyOperationID == applyOperationID,
                      launchGeneration == ownedGeneration else {
                    throw CancellationError()
                }
                if nativeHostAttached {
                    applyDesiredPlaybackAction()
                    return
                }

                // A native host can disappear while a replacement is loading.
                // Preserve the established fallback contract by relaunching the
                // already-selected Scene on the ordinary desktop surface.
                Self.logger.error("Native wallpaper host did not acknowledge the switched Scene; relaunching with the desktop-window fallback")
                hasReadyConfiguration = false
                try await terminateOwnedProcessAndWait(clearConfiguration: false)
                try Task.checkCancellation()
                guard activeApplyOperationID == applyOperationID else {
                    throw CancellationError()
                }
                let fallbackConfiguration = configurationWithoutNativeWallpaperSurface(
                    switchConfiguration
                )
                activeLaunchConfiguration = fallbackConfiguration
                let fallbackGeneration = try launch(fallbackConfiguration)
                ownedGeneration = fallbackGeneration
                try await waitForReadiness(
                    configuration: fallbackConfiguration,
                    generation: fallbackGeneration
                )
                consumeFallbackSnapshot(from: fallbackConfiguration)
                pendingReadinessGeneration = nil
                hasReadyConfiguration = true
                applyDesiredPlaybackAction()
                return
            } catch {
                if pendingProjectSwitchRequestToken == requestToken {
                    pendingProjectSwitchRequestToken = nil
                }
                // A provider-reported load failure leaves its previous Scene
                // intact. Cancellation, timeout, or child loss is less certain;
                // release only the exact process generation involved.
                let providerKeptPreviousScene: Bool
                if case .providerRejected = error as? SceneRuntimeError {
                    providerKeptPreviousScene = true
                } else {
                    providerKeptPreviousScene = false
                }
                if providerKeptPreviousScene,
                   activeApplyOperationID == applyOperationID {
                    if playbackIntentRevision == playbackIntentRevisionAtApply {
                        userRequestedMute = previousUserRequestedMute
                        desiredAction = previousDesiredAction
                    }
                    applyDesiredPlaybackAction()
                }
                if !providerKeptPreviousScene,
                   activeApplyOperationID == applyOperationID {
                    if launchGeneration == ownedGeneration {
                        terminateOwnedProcess(clearConfiguration: true)
                    } else if process?.isRunning != true {
                        activeLaunchConfiguration = nil
                        hasReadyConfiguration = false
                    }
                }
                throw error
            }
        }

        // Disable policy-driven relaunch before termination starts. The wait
        // below yields while the old child exits; without this gate a .play
        // transition could resurrect the superseded Scene during that gap.
        hasReadyConfiguration = false
        try await terminateOwnedProcessAndWait(clearConfiguration: false)
        try Task.checkCancellation()
        guard activeApplyOperationID == applyOperationID else {
            throw CancellationError()
        }
        activeLaunchConfiguration = configuration
        hasReadyConfiguration = false
        var ownedGeneration: UUID?
        do {
            var readyConfiguration = configuration
            var generation = try launch(readyConfiguration)
            ownedGeneration = generation
            if desiredAction != .mute { desiredAction = .play }
            try await waitForReadiness(
                configuration: readyConfiguration,
                generation: generation
            )
            consumeFallbackSnapshot(from: readyConfiguration)
            if !(await attachNativeWallpaperHostIfNeeded(
                configuration: readyConfiguration,
                generation: generation
            )) {
                try Task.checkCancellation()
                guard activeApplyOperationID == applyOperationID,
                      launchGeneration == generation else {
                    throw CancellationError()
                }
                Self.logger.error("Native wallpaper host did not acknowledge the Scene; relaunching with the desktop-window fallback")
                try await terminateOwnedProcessAndWait(clearConfiguration: false)
                try Task.checkCancellation()
                guard activeApplyOperationID == applyOperationID else {
                    throw CancellationError()
                }
                readyConfiguration = configurationWithoutNativeWallpaperSurface(readyConfiguration)
                activeLaunchConfiguration = readyConfiguration
                generation = try launch(readyConfiguration)
                ownedGeneration = generation
                try await waitForReadiness(
                    configuration: readyConfiguration,
                    generation: generation
                )
                consumeFallbackSnapshot(from: readyConfiguration)
            }
            if launchGeneration == generation {
                pendingReadinessGeneration = nil
                hasReadyConfiguration = true
                applyDesiredPlaybackAction()
            }
        } catch {
            if activeApplyOperationID == applyOperationID,
               let ownedGeneration,
               launchGeneration == ownedGeneration {
                pendingReadinessGeneration = nil
                terminateOwnedProcess(clearConfiguration: true)
            } else if activeApplyOperationID == applyOperationID,
                      ownedGeneration == nil {
                activeLaunchConfiguration = nil
                hasReadyConfiguration = false
            }
            throw error
        }
    }

    private func canSwitchProjectInPlace(
        from current: LaunchConfiguration,
        to replacement: LaunchConfiguration
    ) -> Bool {
        guard supportsLiveProjectSwitch,
              current.executableURL == replacement.executableURL,
              current.workingDirectoryURL == replacement.workingDirectoryURL else {
            return false
        }

        let currentUsesNativeSurface = current.environment["KEIRA_NATIVE_WALLPAPER_SESSION_PATH"] != nil
        let replacementUsesNativeSurface = replacement.environment["KEIRA_NATIVE_WALLPAPER_SESSION_PATH"] != nil
        guard currentUsesNativeSurface == replacementUsesNativeSurface else {
            return false
        }
        return persistentEnvironment(from: current.environment)
            == persistentEnvironment(from: replacement.environment)
    }

    private func persistentEnvironment(from environment: [String: String]) -> [String: String] {
        environment.filter { key, _ in
            if key == "SCENE_GUI_PROJECT" || key == "SCENE_WALLPAPER_MUTED" {
                return false
            }
            if key.hasPrefix("KEIRA_SCENE_PRESENTATION_"),
               providerCapabilities.contains(Self.livePresentationCapability) {
                return false
            }
            if key.hasPrefix("SCENE_USER_PROPERTY_") {
                return false
            }
            if [
                "KEIRA_NATIVE_WALLPAPER_ENTRY_ID",
                "KEIRA_NATIVE_WALLPAPER_SESSION_PATH",
                "KEIRA_NATIVE_WALLPAPER_SESSION_TOKEN",
                "KEIRA_SCENE_STATUS_FILE",
                "KEIRA_SCENE_STATUS_TOKEN",
                "KEIRA_SCENE_OUTPUT_SCALING",
                "KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH",
            ].contains(key) {
                return false
            }
            return true
        }
    }

    private func configurationForPersistentProcess(
        _ replacement: LaunchConfiguration,
        retainingStatusFrom current: LaunchConfiguration
    ) -> LaunchConfiguration {
        var environment = replacement.environment
        for key in [
            "KEIRA_SCENE_STATUS_FILE",
            "KEIRA_SCENE_STATUS_TOKEN",
            "KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH",
        ] {
            environment[key] = current.environment[key]
        }
        let snapshot = providerCapabilities.contains("async-snapshot-v1")
            ? replacement.fallbackSnapshotURL : current.fallbackSnapshotURL
        environment["KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH"] = snapshot.path
        return LaunchConfiguration(
            executableURL: replacement.executableURL,
            workingDirectoryURL: replacement.workingDirectoryURL,
            projectID: replacement.projectID,
            projectManifestURL: replacement.projectManifestURL,
            volumeMuted: replacement.volumeMuted,
            environment: environment,
            statusFileURL: current.statusFileURL,
            statusToken: current.statusToken,
            fallbackSnapshotURL: snapshot,
            logFileURL: current.logFileURL
        )
    }

    private func writeProjectSwitchCommand(
        configuration: LaunchConfiguration,
        requestToken: String,
        userProperties: [String: JSONValue],
        muted: Bool,
        presentation: PresentationCommand?
    ) throws {
        guard let controlWriteHandle else {
            throw SceneRuntimeError.launchFailed("the live project-switch channel is unavailable")
        }
        let properties = Dictionary(
            uniqueKeysWithValues: userProperties.compactMap { identifier, value in
                isSafeEnvironmentIdentifier(identifier)
                    ? (identifier, environmentString(for: value))
                    : nil
            }
        )
        guard properties.count <= Self.providerCommandMaxProperties else {
            throw SceneRuntimeError.providerRejected(
                "the Scene has too many live properties for the provider protocol"
            )
        }
        guard properties.allSatisfy({ name, value in
            name.utf8.count <= Self.providerCommandMaxPropertyNameBytes
                && value.utf8.count <= Self.providerCommandMaxPropertyValueBytes
        }) else {
            throw SceneRuntimeError.providerRejected(
                "a Scene property exceeds the provider protocol size limit"
            )
        }
        guard configuration.projectManifestURL.path.utf8.count
                <= Self.providerCommandMaxPathBytes,
              requestToken.utf8.count <= Self.providerCommandMaxRequestTokenBytes else {
            throw SceneRuntimeError.providerRejected(
                "the Scene project path exceeds the provider protocol size limit"
            )
        }
        let nativeSession: NativeWallpaperSessionCommand?
        if let entryID = configuration.environment["KEIRA_NATIVE_WALLPAPER_ENTRY_ID"],
           let path = configuration.environment["KEIRA_NATIVE_WALLPAPER_SESSION_PATH"],
           let token = configuration.environment["KEIRA_NATIVE_WALLPAPER_SESSION_TOKEN"] {
            nativeSession = NativeWallpaperSessionCommand(
                entryID: entryID,
                path: path,
                token: token
            )
        } else {
            nativeSession = nil
        }
        do {
            var data = try JSONEncoder().encode(ProjectSwitchCommand(
                projectManifestPath: configuration.projectManifestURL.path,
                requestToken: requestToken,
                properties: properties,
                muted: muted,
                outputScalingMode: Int(
                    configuration.environment["KEIRA_SCENE_OUTPUT_SCALING"] ?? "2"
                ) ?? 2,
                presentation: presentation,
                nativeWallpaperSession: nativeSession,
                fallbackSnapshotPath: providerCapabilities.contains("async-snapshot-v1")
                    ? configuration.fallbackSnapshotURL.path : nil
            ))
            guard data.count + 1 <= Self.providerCommandMaxLineBytes else {
                throw SceneRuntimeError.providerRejected(
                    "the Scene switch command exceeds the provider protocol size limit"
                )
            }
            data.append(0x0A)
            try controlWriteHandle.write(contentsOf: data)
        } catch let error as SceneRuntimeError {
            throw error
        } catch {
            providerCapabilities.remove(Self.liveProjectSwitchCapability)
            throw SceneRuntimeError.launchFailed(
                "the live project-switch command could not be delivered: \(error.localizedDescription)"
            )
        }
    }

    private func waitForProjectSwitchReadiness(
        configuration: LaunchConfiguration,
        generation: UUID,
        requestToken: String
    ) async throws {
        let attemptCount = Self.providerReadinessTimeoutMilliseconds
            / Self.projectSwitchReadinessPollIntervalMilliseconds
        for _ in 0 ..< attemptCount {
            try Task.checkCancellation()
            guard launchGeneration == generation,
                  pendingProjectSwitchRequestToken == requestToken else {
                throw CancellationError()
            }

            if let data = try? Data(contentsOf: configuration.statusFileURL),
               let providerStatus = try? JSONDecoder().decode(ProviderStatus.self, from: data),
               providerStatus.requestToken == requestToken {
                guard providerStatus.token == configuration.statusToken,
                      let activeProcessIdentifier = process?.processIdentifier,
                      providerStatus.pid == activeProcessIdentifier,
                      providerStatus.protocolVersion == SceneRuntimeLocator.supportedProtocolVersion else {
                    try await Task.sleep(
                        for: .milliseconds(Self.projectSwitchReadinessPollIntervalMilliseconds)
                    )
                    continue
                }
                switch providerStatus.status {
                case "ready":
                    guard process?.isRunning == true else {
                        throw SceneRuntimeError.launchFailed(
                            "the provider exited before presenting the replacement Scene"
                        )
                    }
                    if configuration.environment["KEIRA_SCENE_PREVIEW_SURFACE"] == "1" {
                        previewSurfaceID = providerStatus.previewSurfaceID
                    }
                    providerCapabilities = Set(providerStatus.capabilities ?? [])
                    return
                case "error":
                    throw SceneRuntimeError.providerRejected(
                        providerStatus.message ?? "the provider could not load the replacement Scene"
                    )
                default:
                    break
                }
            }

            guard process?.isRunning == true else {
                throw SceneRuntimeError.launchFailed("the provider exited during a Scene switch")
            }
            try await Task.sleep(
                for: .milliseconds(Self.projectSwitchReadinessPollIntervalMilliseconds)
            )
        }
        throw SceneRuntimeError.providerReadinessTimedOut
    }

    func play() {
        recordPlaybackIntent()
        desiredAction = .play
        startPlayback()
    }

    func mute() {
        recordPlaybackIntent()
        desiredAction = .mute
        startPlayback()
    }

    private func startPlayback() {
        if let process, process.isRunning {
            guard !isStoppingIntentionally else { return }
            if pendingReadinessGeneration == nil && pendingProjectSwitchRequestToken == nil {
                applyDesiredPlaybackAction()
            }
            return
        }
        guard hasReadyConfiguration, relaunchTask == nil else { return }
        let operationID = UUID()
        relaunchOperationID = operationID
        relaunchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.relaunchOperationID == operationID {
                    self.relaunchTask = nil
                }
            }
            var ownedGeneration: UUID?
            do {
                guard self.relaunchOperationID == operationID,
                      self.process?.isRunning != true,
                      self.pendingReadinessGeneration == nil,
                      self.desiredAction == .play || self.desiredAction == .mute,
                      let configuration = self.activeLaunchConfiguration else { return }
                var readyConfiguration = configuration
                var generation = try self.launch(readyConfiguration)
                ownedGeneration = generation
                try await self.waitForReadiness(
                    configuration: readyConfiguration,
                    generation: generation
                )
                self.consumeFallbackSnapshot(from: readyConfiguration)
                if !(await self.attachNativeWallpaperHostIfNeeded(
                    configuration: readyConfiguration,
                    generation: generation
                )) {
                    Self.logger.error("Native wallpaper host did not acknowledge the resumed Scene; relaunching with the desktop-window fallback")
                    try await self.terminateOwnedProcessAndWait(
                        clearConfiguration: false,
                        preservingRelaunchOperation: true
                    )
                    guard self.relaunchOperationID == operationID else {
                        throw CancellationError()
                    }
                    readyConfiguration = self.configurationWithoutNativeWallpaperSurface(
                        readyConfiguration
                    )
                    self.activeLaunchConfiguration = readyConfiguration
                    generation = try self.launch(readyConfiguration)
                    ownedGeneration = generation
                    try await self.waitForReadiness(
                        configuration: readyConfiguration,
                        generation: generation
                    )
                    self.consumeFallbackSnapshot(from: readyConfiguration)
                }
                self.pendingReadinessGeneration = nil
                self.applyDesiredPlaybackAction()
            } catch {
                let ownsCurrentLaunch = ownedGeneration.map {
                    self.launchGeneration == $0
                } ?? true
                if self.relaunchOperationID == operationID, ownsCurrentLaunch {
                    self.pendingReadinessGeneration = nil
                    self.terminateOwnedProcess(clearConfiguration: true)
                    self.onRuntimeFailure?(error)
                }
            }
        }
    }

    /// Changes the wallpaper's own mute preference without altering the
    /// policy action or replacing the provider process.
    func setUserMuted(_ muted: Bool) {
        recordPlaybackIntent()
        userRequestedMute = muted
        guard desiredAction != .mute else { return }
        writeMutedCommand(muted)
    }

    func pause() {
        recordPlaybackIntent()
        desiredAction = .pause
        spectrumDelivery.stop()
        mediaDelivery.stop()
        guard let process, process.isRunning else { return }
        // Loading a replacement is forced awake until its first frame is the
        // committed handoff boundary. Preserve the desired policy now and
        // deliver SIGUSR1 from applyDesiredPlaybackAction after readiness.
        guard pendingReadinessGeneration == nil,
              pendingProjectSwitchRequestToken == nil else { return }
        _ = Darwin.kill(process.processIdentifier, SIGUSR1)
    }

    /// Applies property changes to the currently running provider without replacing it.
    /// Returns false when the installed provider does not advertise the live protocol,
    /// allowing the caller to retain a compatibility reload path.
    @discardableResult
    func applyUserProperties(_ properties: [String: JSONValue]) -> Bool {
        updateStoredConfiguration(with: properties)
        guard supportsLiveUserProperties else { return false }
        pendingLiveUserProperties = properties
        scheduleLivePropertyFlush()
        return true
    }

    private static func presentationCommand(_ presentation: WallpaperPresentation) -> PresentationCommand {
        var normalized = presentation
        normalized.normalize()
        return PresentationCommand(
            outputScalingMode: Self.providerScalingMode(for: normalized.scaling),
            freeFraming: normalized.scaling == .free,
            horizontalPosition: normalized.horizontalPosition,
            verticalPosition: normalized.verticalPosition,
            zoom: normalized.zoom,
            flippedHorizontally: normalized.isFlippedHorizontally,
            imageFilter: normalized.imageFilter.rawValue,
            imageFilterStrength: normalized.imageFilterStrength,
            tintHex: normalized.tintHex,
            tintStrength: normalized.tintStrength,
            brightness: normalized.brightness,
            contrast: normalized.contrast,
            saturation: normalized.saturation,
            hueShift: normalized.hueShift,
            audioVolume: normalized.audioVolume,
            playbackRate: normalized.playbackRate
        )
    }

    @discardableResult
    func applyPresentation(_ presentation: WallpaperPresentation) -> Bool {
        updateStoredConfiguration(with: presentation)
        guard providerCapabilities.contains(Self.livePresentationCapability),
              let controlWriteHandle,
              process?.isRunning == true else { return false }
        do {
            var data = try JSONEncoder().encode(Self.presentationCommand(presentation))
            data.append(0x0A)
            try controlWriteHandle.write(contentsOf: data)
            return true
        } catch {
            providerCapabilities.remove(Self.livePresentationCapability)
            return false
        }
    }

    func suspendAndRelease() {
        recordPlaybackIntent()
        // A public release supersedes any apply task that may currently be
        // suspended while waiting for an older child to terminate. Revoking
        // ownership before termination prevents that task from launching its
        // replacement after the release request.
        activeApplyOperationID = UUID()
        desiredAction = .stopAndRelease
        // A Scene that has never reached provider readiness is not an active
        // wallpaper yet. Do not let a later policy transition resurrect it
        // behind WallpaperStore's applied-state bookkeeping.
        terminateOwnedProcess(clearConfiguration: !hasReadyConfiguration)
    }

    func stopAndRelease() {
        recordPlaybackIntent()
        activeApplyOperationID = UUID()
        desiredAction = .stopAndRelease
        terminateOwnedProcess(clearConfiguration: true)
    }

    private func recordPlaybackIntent() {
        playbackIntentRevision &+= 1
    }

    @discardableResult
    private func launch(_ configuration: LaunchConfiguration) throws -> UUID {
        guard process?.isRunning != true else {
            throw SceneRuntimeError.providerTerminationTimedOut
        }
        try? fileManager.removeItem(at: configuration.statusFileURL)
        resetFallbackSnapshot(at: configuration.fallbackSnapshotURL)
        closeControlChannel()
        providerCapabilities.removeAll()
        let process = Process()
        process.executableURL = configuration.executableURL
        process.currentDirectoryURL = configuration.workingDirectoryURL
        var environment = configuration.environment
        // A suspended renderer can be relaunched long after its initial Apply.
        // Start with the latest audio intent even before the control pipe is ready.
        environment["SCENE_WALLPAPER_MUTED"] = (userRequestedMute || suppressesSceneAudio || configuration.volumeMuted
            || desiredAction == .mute) ? "1" : "0"
        if let batteryRenderLimits {
            environment.merge(
                Self.providerBatteryEnvironment(for: batteryRenderLimits, base: environment),
                uniquingKeysWith: { _, capped in capped }
            )
        }
        if environment["KEIRA_SCENE_PREPARE"] == "1" { process.qualityOfService = .background }
        process.environment = environment
        let controlPipe = Pipe()
        process.standardInput = controlPipe

        let logHandle = try makeLogFileHandle(at: configuration.logFileURL)
        process.standardOutput = logHandle
        process.standardError = logHandle

        let generation = UUID()
        launchGeneration = generation
        pendingReadinessGeneration = generation
        isStoppingIntentionally = false
        process.terminationHandler = { [weak self] terminatedProcess in
            Task { @MainActor [weak self] in
                Self.activeProviderPIDs.remove(terminatedProcess.processIdentifier)
                Self.activeProviderLogPaths.remove(
                    configuration.logFileURL.standardizedFileURL.path
                )
                guard let self, self.process === terminatedProcess else { return }
                self.logFileHandle?.closeFile()
                self.logFileHandle = nil
                self.process = nil
                self.closeControlChannel()
                let wasIntentional = self.isStoppingIntentionally
                self.isStoppingIntentionally = false
                guard self.launchGeneration == generation else { return }
                guard !wasIntentional,
                      self.pendingReadinessGeneration != generation else { return }
                self.activeLaunchConfiguration = nil
                self.onRuntimeFailure?(
                    SceneRuntimeError.launchFailed(
                        "the provider exited with status \(terminatedProcess.terminationStatus)"
                    )
                )
            }
        }

        do {
            try process.run()
        } catch {
            controlPipe.fileHandleForWriting.closeFile()
            controlPipe.fileHandleForReading.closeFile()
            logHandle.closeFile()
            throw SceneRuntimeError.launchFailed(error.localizedDescription)
        }

        // The child inherited the read end during run(); Keira only retains
        // the write end so EOF is delivered promptly when the exact child stops.
        controlPipe.fileHandleForReading.closeFile()
        controlWriteHandle = controlPipe.fileHandleForWriting
        self.process = process
        Self.activeProviderPIDs.insert(process.processIdentifier)
        launchedBatteryRenderLimits = batteryRenderLimits
        logFileHandle = logHandle
        Self.activeProviderLogPaths.insert(configuration.logFileURL.standardizedFileURL.path)
        let surfaceMode = configuration.environment["KEIRA_NATIVE_WALLPAPER_SESSION_PATH"] == nil
            ? "desktop"
            : "native"
        Self.logger.info(
            "Launched Scene provider pid=\(process.processIdentifier, privacy: .public) surface=\(surfaceMode, privacy: .public) log=\(configuration.logFileURL.lastPathComponent, privacy: .public); initial ready-frame deadline=\(Self.initialReadinessTimeoutMilliseconds, privacy: .public) ms"
        )
        return generation
    }

    private func terminateOwnedProcess(clearConfiguration: Bool) {
        relaunchOperationID = UUID()
        relaunchTask?.cancel()
        relaunchTask = nil
        launchGeneration = UUID()
        pendingReadinessGeneration = nil
        pendingProjectSwitchRequestToken = nil
        isStoppingIntentionally = true
        let runningProcess = process
        if let runningProcess, runningProcess.isRunning {
            // Closing the command pipe first lets the helper leave its render
            // loop voluntarily. Never escalate to SIGKILL: abrupt IOSurface /
            // Metal teardown has triggered AGX kernel panics on affected macOS
            // builds, turning an app failure into a full machine restart.
            closeControlChannel()
            runningProcess.terminate()
        } else {
            process = nil
            closeControlChannel()
            logFileHandle?.closeFile()
            logFileHandle = nil
        }
        if clearConfiguration {
            activeLaunchConfiguration = nil
            hasReadyConfiguration = false
        }
    }

    private func terminateOwnedProcessAndWait(
        clearConfiguration: Bool,
        preservingRelaunchOperation: Bool = false
    ) async throws {
        if !preservingRelaunchOperation {
            relaunchOperationID = UUID()
            relaunchTask?.cancel()
            relaunchTask = nil
        }
        launchGeneration = UUID()
        pendingReadinessGeneration = nil
        pendingProjectSwitchRequestToken = nil
        isStoppingIntentionally = true

        guard let runningProcess = process, runningProcess.isRunning else {
            process = nil
            closeControlChannel()
            logFileHandle?.closeFile()
            logFileHandle = nil
            if clearConfiguration {
                activeLaunchConfiguration = nil
                hasReadyConfiguration = false
            }
            return
        }

        closeControlChannel()
        runningProcess.terminate()

        for _ in 0 ..< 100 where runningProcess.isRunning {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if runningProcess.isRunning {
            // Do not detach and launch a second Metal process, and do not force
            // kill the first one. Keeping ownership is the safe failure mode.
            throw SceneRuntimeError.providerTerminationTimedOut
        }

        // Another apply can interleave while the bounded termination wait is
        // suspended. Never clear ownership or the log handle of a newer child.
        if process === runningProcess {
            process = nil
            closeControlChannel()
            logFileHandle?.closeFile()
            logFileHandle = nil
        }
        if clearConfiguration {
            activeLaunchConfiguration = nil
            hasReadyConfiguration = false
        }
    }

    private func waitForReadiness(
        configuration: LaunchConfiguration,
        generation: UUID
    ) async throws {
        let attemptCount = Self.initialReadinessTimeoutMilliseconds
            / Self.initialReadinessPollIntervalMilliseconds
        var lastObservedPhase: String?
        for _ in 0 ..< attemptCount {
            try Task.checkCancellation()
            guard launchGeneration == generation else {
                throw CancellationError()
            }

            // A failed preview can leave a valid “loading” status behind.
            // Once the termination handler clears the child, no later record
            // can match its PID. Do not wait out the shader warmup deadline.
            guard let activeProcessIdentifier = process?.processIdentifier else {
                throw SceneRuntimeError.launchFailed("the provider exited during startup")
            }
            if let data = try? Data(contentsOf: configuration.statusFileURL),
               let providerStatus = try? JSONDecoder().decode(ProviderStatus.self, from: data) {
                guard providerStatus.token == configuration.statusToken,
                      providerStatus.pid == activeProcessIdentifier,
                      providerStatus.protocolVersion == SceneRuntimeLocator.supportedProtocolVersion else {
                    try await Task.sleep(
                        for: .milliseconds(Self.initialReadinessPollIntervalMilliseconds)
                    )
                    continue
                }
                switch providerStatus.status {
                case "ready":
                    guard process?.isRunning == true else {
                        throw SceneRuntimeError.launchFailed("the provider exited before presenting a frame")
                    }
                    if configuration.environment["KEIRA_SCENE_PREVIEW_SURFACE"] == "1" {
                        previewSurfaceID = providerStatus.previewSurfaceID
                    }
                    providerCapabilities = Set(providerStatus.capabilities ?? [])
                    if supportsLiveUserProperties, pendingLiveUserProperties != nil {
                        scheduleLivePropertyFlush()
                    }
                    Self.logger.info(
                        "Scene provider pid=\(providerStatus.pid, privacy: .public) reported its first ready frame"
                    )
                    return
                case "error":
                    Self.logger.error(
                        "Scene provider pid=\(providerStatus.pid, privacy: .public) rejected startup: \(providerStatus.message ?? "unknown load error", privacy: .public)"
                    )
                    throw SceneRuntimeError.providerRejected(
                        providerStatus.message ?? "the provider returned an unknown load error"
                    )
                default:
                    lastObservedPhase = providerStatus.status
                    break
                }
            }

            guard process?.isRunning == true else {
                Self.logger.error("Scene provider exited before initial ready-frame acknowledgement")
                throw SceneRuntimeError.launchFailed("the provider exited during startup")
            }
            try await Task.sleep(
                for: .milliseconds(Self.initialReadinessPollIntervalMilliseconds)
            )
        }
        let surfaceMode = configuration.environment["KEIRA_NATIVE_WALLPAPER_SESSION_PATH"] == nil
            ? "desktop"
            : "native"
        Self.logger.error(
            "Scene provider surface=\(surfaceMode, privacy: .public) phase=\(lastObservedPhase ?? "no-status", privacy: .public) log=\(configuration.logFileURL.lastPathComponent, privacy: .public) exceeded the \(Self.initialReadinessTimeoutMilliseconds, privacy: .public) ms initial ready-frame deadline; requesting normal termination"
        )
        throw SceneRuntimeError.providerReadinessTimedOut
    }

    /// The provider's ready handshake proves it rendered a frame, but does not
    /// prove WallpaperAgent is presenting that frame. For native sessions, wake
    /// the extension and require its exact entry/token/PID acknowledgement.
    /// Give WallpaperAgent a bounded opportunity to attach the same live
    /// IOSurface. Returning success without that exact acknowledgement leaves a
    /// healthy but headless renderer running while the user sees only the cached
    /// still. If the deadline expires, the caller relaunches on Keira's ordinary
    /// desktop window so Apply remains visibly successful and truthful.
    private func attachNativeWallpaperHostIfNeeded(
        configuration: LaunchConfiguration,
        generation: UUID
    ) async -> Bool {
        guard let entryID = configuration.environment["KEIRA_NATIVE_WALLPAPER_ENTRY_ID"],
              let sessionToken = configuration.environment["KEIRA_NATIVE_WALLPAPER_SESSION_TOKEN"],
              let providerPID = process?.processIdentifier
        else { return true }

        NativeWallpaperExtensionPublisher.notifySceneSessionReady()
        let attemptCount = Self.nativeHostAttachmentTimeoutMilliseconds
            / Self.nativeHostAttachmentPollIntervalMilliseconds
        for _ in 0 ..< attemptCount {
            guard launchGeneration == generation,
                  process?.isRunning == true else { return false }
            if NativeWallpaperExtensionPublisher.nativeHostAcknowledgesScene(
                entryID: entryID,
                sessionToken: sessionToken,
                providerPID: providerPID
            ) {
                return true
            }
            do {
                try await Task.sleep(
                    for: .milliseconds(Self.nativeHostAttachmentPollIntervalMilliseconds)
                )
            } catch {
                return false
            }
        }
        guard launchGeneration == generation, process?.isRunning == true else {
            return false
        }
        Self.logger.error(
            "Native wallpaper host did not acknowledge the exact Scene session within \(Self.nativeHostAttachmentTimeoutMilliseconds, privacy: .public) ms; later Scene applies in this app session will use the desktop provider directly"
        )
        nativeRouteRetryPolicy.recordAttachmentTimeout()
        NativeWallpaperExtensionPublisher.notifySceneSessionReady()
        return false
    }

    private func configurationWithoutNativeWallpaperSurface(
        _ configuration: LaunchConfiguration
    ) -> LaunchConfiguration {
        var environment = configuration.environment
        for key in environment.keys.filter({ $0.hasPrefix("KEIRA_NATIVE_WALLPAPER_") }) {
            environment.removeValue(forKey: key)
        }
        return LaunchConfiguration(
            executableURL: configuration.executableURL,
            workingDirectoryURL: configuration.workingDirectoryURL,
            projectID: configuration.projectID,
            projectManifestURL: configuration.projectManifestURL,
            volumeMuted: configuration.volumeMuted,
            environment: environment,
            statusFileURL: configuration.statusFileURL,
            statusToken: configuration.statusToken,
            fallbackSnapshotURL: configuration.fallbackSnapshotURL,
            logFileURL: configuration.logFileURL
        )
    }

    private func updateMediaDelivery() {
        guard allowsMediaIntegration, isRunning, desiredAction == .play || desiredAction == .mute,
              pendingReadinessGeneration == nil, pendingProjectSwitchRequestToken == nil,
              let handle = controlWriteHandle, let configuration = activeLaunchConfiguration,
              SceneMediaDelivery.enabled(consent: allowsMediaIntegration, environment: configuration.environment,
                                         capabilities: providerCapabilities, executable: configuration.executableURL) else {
            mediaDelivery.stop()
            return
        }
        mediaDelivery.start(pipe: handle)
    }

    private func applyDesiredPlaybackAction() {
        guard let process, process.isRunning else { return }
        updateMediaDelivery()
        if desiredAction == .play || desiredAction == .mute,
           let handle = controlWriteHandle, let environment = activeLaunchConfiguration?.environment,
           SceneSpectrumDelivery.enabled(environment: environment, capabilities: providerCapabilities) {
            spectrumDelivery.start(pipe: handle)
        } else {
            spectrumDelivery.stop()
        }
        switch desiredAction {
        case .play:
            guard !refreshRenderLimitsIfNeeded(process) else { return }
            _ = Darwin.kill(process.processIdentifier, SIGUSR2)
            writeMutedCommand(userRequestedMute)
        case .mute:
            guard !refreshRenderLimitsIfNeeded(process) else { return }
            _ = Darwin.kill(process.processIdentifier, SIGUSR2)
            writeMutedCommand(true)
        case .pause:
            _ = Darwin.kill(process.processIdentifier, SIGUSR1)
        case .stopAndRelease:
            terminateOwnedProcess(clearConfiguration: false)
        }
    }

    /// Render scale and FPS are immutable within the provider process. Retain
    /// the selected Scene configuration and let the owned process exit normally
    /// before restoring it with the latest power limits. A new Apply owns the
    /// process once it changes the operation ID.
    private func refreshRenderLimitsIfNeeded(_ process: Process) -> Bool {
        guard launchedBatteryRenderLimits != batteryRenderLimits,
              let configuration = activeLaunchConfiguration,
              let current = process.environment else { return false }
        let keys = [
            "SCENE_GUI_MAX_FPS",
            "KEIRA_SCENE_METALFX",
            "KEIRA_SCENE_METALFX_SCALE",
            "KEIRA_SCENE_DYNAMIC_RESOLUTION",
        ]
        let base = configuration.environment
        let caps = batteryRenderLimits.map { Self.providerBatteryEnvironment(for: $0, base: base) } ?? [:]
        guard keys.contains(where: { current[$0] != (caps[$0] ?? base[$0]) }) else {
            launchedBatteryRenderLimits = batteryRenderLimits
            return false
        }
        if renderLimitsRefreshTask != nil { return true }

        let applyID = activeApplyOperationID
        renderLimitsRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.renderLimitsRefreshTask = nil }
            guard self.activeApplyOperationID == applyID,
                  self.process === process,
                  self.desiredAction == .play || self.desiredAction == .mute else { return }
            do {
                try await self.terminateOwnedProcessAndWait(clearConfiguration: false)
                guard self.activeApplyOperationID == applyID,
                      self.desiredAction == .play || self.desiredAction == .mute else { return }
                self.startPlayback()
            } catch {
                guard self.activeApplyOperationID == applyID else { return }
                self.onRuntimeFailure?(error)
            }
        }
        return true
    }

    // Preview windows forward only their own normalized pointer events. Never
    // start the desktop input monitors for a preview or wait on a stalled child.
    func previewPointer(_ point: CGPoint, phase: String) {
        guard activeLaunchConfiguration?.environment["KEIRA_SCENE_PREVIEW_POINTER"] == "1",
              isRunning, let controlWriteHandle,
              (0...1).contains(point.x), (0...1).contains(point.y),
              ["move", "down", "up"].contains(phase),
              var data = try? JSONSerialization.data(withJSONObject: [
                "command": "preview-pointer-v1", "x": point.x, "y": point.y, "phase": phase
              ]) else { return }
        let fd = controlWriteHandle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return }
        defer { _ = fcntl(fd, F_SETFL, flags) }
        data.append(0x0A)
        _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    private func writeMutedCommand(_ muted: Bool) {
        let effectiveMute = muted || suppressesSceneAudio || activeLaunchConfiguration?.volumeMuted == true
        guard supportsLiveMuted,
              let controlWriteHandle,
              var data = try? JSONEncoder().encode(MutedCommand(muted: effectiveMute)) else { return }
        data.append(0x0A)
        try? controlWriteHandle.write(contentsOf: data)
    }

    private func updateStoredConfiguration(with properties: [String: JSONValue]) {
        guard let configuration = activeLaunchConfiguration else { return }
        var environment = configuration.environment.filter {
            !$0.key.hasPrefix("SCENE_USER_PROPERTY_")
        }
        for (identifier, value) in properties where isSafeEnvironmentIdentifier(identifier) {
            environment["SCENE_USER_PROPERTY_\(identifier)"] = environmentString(for: value)
        }
        activeLaunchConfiguration = LaunchConfiguration(
            executableURL: configuration.executableURL,
            workingDirectoryURL: configuration.workingDirectoryURL,
            projectID: configuration.projectID,
            projectManifestURL: configuration.projectManifestURL,
            volumeMuted: configuration.volumeMuted,
            environment: environment,
            statusFileURL: configuration.statusFileURL,
            statusToken: configuration.statusToken,
            fallbackSnapshotURL: configuration.fallbackSnapshotURL,
            logFileURL: configuration.logFileURL
        )
    }

    private func updateStoredConfiguration(with presentation: WallpaperPresentation) {
        guard let configuration = activeLaunchConfiguration else { return }
        var normalized = presentation
        normalized.normalize()
        var environment = configuration.environment
        environment["KEIRA_SCENE_OUTPUT_SCALING"] = String(
            Self.providerScalingMode(for: normalized.scaling)
        )
        environment["KEIRA_SCENE_PRESENTATION_FREE"] = normalized.scaling == .free ? "1" : "0"
        environment["KEIRA_SCENE_PRESENTATION_X"] = String(normalized.horizontalPosition)
        environment["KEIRA_SCENE_PRESENTATION_Y"] = String(normalized.verticalPosition)
        environment["KEIRA_SCENE_PRESENTATION_ZOOM"] = String(normalized.zoom)
        environment["KEIRA_SCENE_PRESENTATION_FLIP_X"] = normalized.isFlippedHorizontally ? "1" : "0"
        environment["KEIRA_SCENE_PRESENTATION_FILTER"] = normalized.imageFilter.rawValue
        environment["KEIRA_SCENE_PRESENTATION_FILTER_STRENGTH"] = String(normalized.imageFilterStrength)
        environment["KEIRA_SCENE_PRESENTATION_TINT"] = normalized.tintHex
        environment["KEIRA_SCENE_PRESENTATION_TINT_STRENGTH"] = String(normalized.tintStrength)
        environment["KEIRA_SCENE_PRESENTATION_BRIGHTNESS"] = String(normalized.brightness)
        environment["KEIRA_SCENE_PRESENTATION_CONTRAST"] = String(normalized.contrast)
        environment["KEIRA_SCENE_PRESENTATION_SATURATION"] = String(normalized.saturation)
        environment["KEIRA_SCENE_PRESENTATION_HUE_SHIFT"] = String(normalized.hueShift)
        environment["KEIRA_SCENE_PRESENTATION_VOLUME"] = String(normalized.audioVolume)
        environment["KEIRA_SCENE_PRESENTATION_RATE"] = String(normalized.playbackRate)
        activeLaunchConfiguration = LaunchConfiguration(
            executableURL: configuration.executableURL,
            workingDirectoryURL: configuration.workingDirectoryURL,
            projectID: configuration.projectID,
            projectManifestURL: configuration.projectManifestURL,
            volumeMuted: normalized.audioVolume <= 0.001,
            environment: environment,
            statusFileURL: configuration.statusFileURL,
            statusToken: configuration.statusToken,
            fallbackSnapshotURL: configuration.fallbackSnapshotURL,
            logFileURL: configuration.logFileURL
        )
    }

    private func scheduleLivePropertyFlush() {
        guard livePropertyFlushTask == nil else { return }
        livePropertyFlushTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.livePropertyFlushTask = nil }
            while !Task.isCancelled, let properties = self.pendingLiveUserProperties {
                self.pendingLiveUserProperties = nil
                self.writeLiveUserProperties(properties)
                do {
                    try await Task.sleep(for: .milliseconds(33))
                } catch {
                    return
                }
            }
        }
    }

    private func writeLiveUserProperties(_ properties: [String: JSONValue]) {
        guard supportsLiveUserProperties, let controlWriteHandle else { return }
        let values = Dictionary(
            uniqueKeysWithValues: properties.compactMap { identifier, value in
                isSafeEnvironmentIdentifier(identifier)
                    ? (identifier, environmentString(for: value))
                    : nil
            }
        )
        do {
            var data = try JSONEncoder().encode(UserPropertiesCommand(properties: values))
            data.append(0x0A)
            try controlWriteHandle.write(contentsOf: data)
            Self.logger.debug("Applied \(values.count) Scene properties to the running provider")
        } catch {
            Self.logger.error("Live Scene property channel failed: \(error.localizedDescription, privacy: .public)")
            providerCapabilities.remove(Self.liveUserPropertiesCapability)
            pendingLiveUserProperties = nil
        }
    }

    private func closeControlChannel() {
        spectrumDelivery.stop()
        mediaDelivery.stop()
        livePropertyFlushTask?.cancel()
        livePropertyFlushTask = nil
        pendingLiveUserProperties = nil
        providerCapabilities.removeAll()
        try? controlWriteHandle?.close()
        controlWriteHandle = nil
    }

    private func validatedProjectManifest(for project: WallpaperProject) throws -> URL {
        let projectDirectoryURL = project.directoryURL
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let manifestURL = projectDirectoryURL
            .appendingPathComponent("project.json", isDirectory: false)
            .standardizedFileURL

        guard isSafeRegularFile(manifestURL) else {
            throw SceneRuntimeError.invalidProject("project.json is missing or is a symbolic link")
        }

        let manifestRoot: [String: JSONValue]
        do {
            let manifestData = try Data(contentsOf: manifestURL, options: [.mappedIfSafe])
            manifestRoot = try JSONDecoder().decode([String: JSONValue].self, from: manifestData)
        } catch {
            throw SceneRuntimeError.invalidProject("project.json is not a valid manifest")
        }

        guard let rawEntryPath = (manifestRoot["file"] ?? .string("scene.json")).stringValue,
              let entryURL = containedProjectURL(for: rawEntryPath, in: projectDirectoryURL) else {
            throw SceneRuntimeError.invalidProject(
                "project.json does not select a safe Scene entry file"
            )
        }
        if entryURL.pathExtension.lowercased() == "pkg", isSafeRegularFile(entryURL) {
            return manifestURL
        }
        guard entryURL.pathExtension.lowercased() == "json", entryURL.path.lowercased() != manifestURL.path.lowercased() else {
            throw SceneRuntimeError.invalidProject(
                "the Scene entry selected by project.json must have a .json extension"
            )
        }

        let packageURL = entryURL
            .deletingPathExtension()
            .appendingPathExtension("pkg")
            .standardizedFileURL
        // The MIT provider reads loose projects when the matching package
        // is absent. Never fall back past an unsafe package.
        var info = stat()
        if lstat(packageURL.path, &info) != 0, errno == ENOENT, isSafeRegularFile(entryURL) {
            return manifestURL
        }
        guard isContained(packageURL, in: projectDirectoryURL),
              isContained(packageURL.resolvingSymlinksInPath(), in: projectDirectoryURL),
              isSafeRegularFile(packageURL) else {
            throw SceneRuntimeError.invalidProject(
                "\(packageURL.lastPathComponent) is missing or is a symbolic link"
            )
        }
        return manifestURL
    }

    private func containedProjectURL(for untrustedPath: String, in directoryURL: URL) -> URL? {
        let trimmedPath = untrustedPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, !trimmedPath.contains("\0") else { return nil }

        // Workshop manifests are authored on Windows, so both separators must
        // receive the same containment checks on macOS.
        let normalizedPath = trimmedPath.replacingOccurrences(of: "\\", with: "/")
        let looksLikeDrivePath = normalizedPath.count >= 2
            && normalizedPath[normalizedPath.index(after: normalizedPath.startIndex)] == ":"
        guard !normalizedPath.hasPrefix("/"),
              !normalizedPath.hasPrefix("//"),
              !looksLikeDrivePath,
              !normalizedPath.contains("://") else {
            return nil
        }

        let components = normalizedPath.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, components.allSatisfy({ $0 != ".." }) else { return nil }

        var candidateURL = directoryURL
        for component in components where component != "." {
            candidateURL.appendPathComponent(String(component), isDirectory: false)
        }
        candidateURL = candidateURL.standardizedFileURL

        guard isContained(candidateURL, in: directoryURL),
              isContained(candidateURL.resolvingSymlinksInPath(), in: directoryURL) else {
            return nil
        }
        return candidateURL
    }

    private func isContained(_ candidateURL: URL, in directoryURL: URL) -> Bool {
        let directoryPath = directoryURL.standardizedFileURL.path
        let candidatePath = candidateURL.standardizedFileURL.path
        return candidatePath == directoryPath || candidatePath.hasPrefix(directoryPath + "/")
    }

    private func isSafeRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private func makeEnvironment(
        projectID: String,
        projectManifestURL: URL,
        assetsDirectoryURL: URL?,
        statusFileURL: URL,
        statusToken: String,
        fallbackSnapshotURL: URL,
        frameRate: Int,
        quality: PlaybackQuality,
        sceneQualityOptions: SceneQualityOptions,
        renderResolutionScale: RenderResolutionScale,
        scaling: WallpaperScaling,
        muted: Bool,
        allowsInteraction: Bool,
        allowsAudioResponse: Bool,
        allowsSceneScripts: Bool,
        userProperties: [String: JSONValue],
        nativeWallpaperEntryID: String?,
        displayIdentifier: String?,
        presentation: WallpaperPresentation,
        spansDisplays: Bool,
        renditionPixelSize: CGSize?,
        preparingDesktopScene: Bool
    ) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["SCENE_GUI_PROJECT"] = projectManifestURL.path
        environment["SCENE_GUI_MAX_FPS"] = String(max(1, frameRate))
        environment["SCENE_GUI_ADAPTIVE_FPS"] = "1"
        environment["SCENE_JS_RUNTIME"] = allowsSceneScripts ? "1" : "0"
        environment["SCENE_NOWPLAYING_POLL"] = "0"
        environment["SCENE_NOWPLAYING_CATALOG_ARTWORK"] = "0"
        environment["SCENE_NOWPLAYING_DISABLE"] = "1"
        environment["SCENE_WALLPAPER_MUTED"] = muted ? "1" : "0"
        environment["SCENE_AUDIO_DISABLE"] = allowsAudioResponse ? "0" : "1"
        environment["SCENE_AUDIO_LIVE"] = allowsAudioResponse ? "1" : "0"
        if let displayIdentifier, !displayIdentifier.isEmpty {
            environment["KEIRA_SCENE_DISPLAY_ID"] = displayIdentifier
        }
        environment["KEIRA_SCENE_SPAN_DISPLAYS"] = spansDisplays ? "1" : "0"
        environment["KEIRA_SCENE_DISPLAY_TOPOLOGY_REVISION"] = String(displayTopologyRevision)
        if let renditionPixelSize,
           renditionPixelSize.width >= 320, renditionPixelSize.width <= 8_192,
           renditionPixelSize.height >= 320, renditionPixelSize.height <= 8_192 {
            environment["KEIRA_SCENE_RENDITION_PIXEL_WIDTH"] = String(Int(renditionPixelSize.width))
            environment["KEIRA_SCENE_RENDITION_PIXEL_HEIGHT"] = String(Int(renditionPixelSize.height))
        }
        environment["KEIRA_SCENE_PRESENTATION_X"] = String(presentation.horizontalPosition)
        environment["KEIRA_SCENE_PRESENTATION_FREE"] = presentation.scaling == .free ? "1" : "0"
        environment["KEIRA_SCENE_PRESENTATION_Y"] = String(presentation.verticalPosition)
        environment["KEIRA_SCENE_PRESENTATION_ZOOM"] = String(presentation.zoom)
        environment["KEIRA_SCENE_PRESENTATION_FLIP_X"] = presentation.isFlippedHorizontally ? "1" : "0"
        environment["KEIRA_SCENE_PRESENTATION_FILTER"] = presentation.imageFilter.rawValue
        environment["KEIRA_SCENE_PRESENTATION_FILTER_STRENGTH"] = String(presentation.imageFilterStrength)
        environment["KEIRA_SCENE_PRESENTATION_TINT"] = presentation.tintHex
        environment["KEIRA_SCENE_PRESENTATION_TINT_STRENGTH"] = String(presentation.tintStrength)
        environment["KEIRA_SCENE_PRESENTATION_BRIGHTNESS"] = String(presentation.brightness)
        environment["KEIRA_SCENE_PRESENTATION_CONTRAST"] = String(presentation.contrast)
        environment["KEIRA_SCENE_PRESENTATION_SATURATION"] = String(presentation.saturation)
        environment["KEIRA_SCENE_PRESENTATION_HUE_SHIFT"] = String(presentation.hueShift)
        environment["KEIRA_SCENE_PRESENTATION_VOLUME"] = String(presentation.audioVolume)
        environment["KEIRA_SCENE_PRESENTATION_RATE"] = String(presentation.playbackRate)
        // An absent key selects standalone loading. Clear stale inherited
        // paths rather than passing an empty string or a placeholder folder.
        environment["KEIRA_SCENE_ASSETS_DIRECTORY"] = assetsDirectoryURL?.path
        let providerValues = [
            "PROVIDER": "1",
            "OUTPUT_SCALING": String(Self.providerScalingMode(for: scaling)),
            "INTERACTION": allowsInteraction ? "1" : "0",
            "STATUS_FILE": statusFileURL.path,
            "STATUS_TOKEN": statusToken,
            "FALLBACK_SNAPSHOT_PATH": fallbackSnapshotURL.path,
            "PROTOCOL_VERSION": String(SceneRuntimeLocator.supportedProtocolVersion),
        ]
        for (suffix, value) in providerValues {
            Self.setProviderEnvironmentValue(suffix: suffix, value: value, in: &environment)
        }
        if renditionPixelSize == nil {
            environment["KEIRA_SCENE_ASYNC_SNAPSHOT"] = "1"
            environment["KEIRA_SCENE_TRANSLATION_CACHE"] = "1"
        }
        let expectedNativeEntryID = NativeWallpaperExtensionPublisher.entryID(for: projectID)
        let hasPreparedNativeEntry = nativeWallpaperEntryID == expectedNativeEntryID
        environment.removeValue(forKey: "KEIRA_SCENE_PREPARE")
        // Native session capabilities are always issued by this host. Do not
        // inherit a stale path or token from the launching environment.
        for key in environment.keys.filter({ $0.hasPrefix("KEIRA_NATIVE_WALLPAPER_") }) {
            environment.removeValue(forKey: key)
        }
        if preparingDesktopScene {
            environment["KEIRA_SCENE_PREPARE"] = "1"
            environment["KEIRA_SCENE_ASYNC_SNAPSHOT"] = "0"
            environment["SCENE_GUI_PROFILE_SECONDS"] = "15"
        }
        if !preparingDesktopScene, nativeRouteRetryPolicy.permitsNativeRoute,
           !spansDisplays, renditionPixelSize == nil,
           displayIdentifier == nil || hasPreparedNativeEntry,
           #available(macOS 26, *),
           NativeWallpaperExtensionPublisher.canRouteSceneNatively(projectID: projectID),
           let session = try? NativeWallpaperExtensionPublisher.prepareSceneSession(
               projectID: projectID, displayIdentifier: displayIdentifier
           ) {
            environment["KEIRA_NATIVE_WALLPAPER_ENTRY_ID"] = session.entryID
            environment["KEIRA_NATIVE_WALLPAPER_SESSION_PATH"] = session.sessionURL.path
            environment["KEIRA_NATIVE_WALLPAPER_SESSION_TOKEN"] = session.token
            if NativeWallpaperExtensionPublisher.requiresFramedScenePixels {
                environment["KEIRA_NATIVE_WALLPAPER_FRAME_PIXELS"] = "1"
            }
        }
        var rendererEnvironment = Self.providerQualityEnvironment(for: quality)
        rendererEnvironment.merge(
            Self.providerSceneQualityEnvironment(for: sceneQualityOptions),
            uniquingKeysWith: { _, explicitValue in explicitValue }
        )
        // Quality controls effects; resolution is an independent user choice.
        // Automatic keeps the provider's output surface native-sized while its
        // GPU-time controller adjusts the internal Scene resolution and lets
        // MetalFX upscale the result. Fixed scales remain deterministic, and
        // Native is the explicit fidelity-first opt-out.
        rendererEnvironment.merge(
            Self.providerResolutionEnvironment(for: renderResolutionScale),
            uniquingKeysWith: { _, resolutionValue in resolutionValue }
        )
        for (key, value) in rendererEnvironment {
            environment[key] = value
        }

        for (identifier, value) in userProperties where isSafeEnvironmentIdentifier(identifier) {
            environment["SCENE_USER_PROPERTY_\(identifier)"] = environmentString(for: value)
        }
        return environment
    }

    static func configurePreview(surface: Bool, pointer: Bool, environment: inout [String: String]) {
        environment.removeValue(forKey: "KEIRA_SCENE_PREVIEW_SURFACE")
        environment.removeValue(forKey: "KEIRA_SCENE_PREVIEW_POINTER")
        guard surface else { return }
        // Both preview and film writers consume the IOSurface directly. No
        // extension presentation layer exists to apply saved framing later.
        environment["KEIRA_SCENE_PREVIEW_SURFACE"] = "1"
        environment["KEIRA_NATIVE_WALLPAPER_FRAME_PIXELS"] = "1"
        if pointer { environment["KEIRA_SCENE_PREVIEW_POINTER"] = "1" }
    }

    static func providerScalingMode(for scaling: WallpaperScaling) -> Int {
        switch scaling {
        case .stretch: 0
        case .free, .fit, .center: 1
        case .fill: 2
        }
    }

    /// Presets control source sampling separately from display resolution.
    /// Only an explicit anti-aliasing setting enables multisampled mesh passes.
    /// The provider resolves these before subsequent single-sample effects.
    static func providerQualityEnvironment(for quality: PlaybackQuality) -> [String: String] {
        let values: [String: String]
        switch quality {
        case .low:
            values = [
                "METALFX": "1",
                "METALFX_SCALE": "0.50",
                "AGGRESSIVE_OPTIMIZATION": "1",
                "DISTORTION_QUALITY": "2",
                "MASK_QUALITY": "2",
                "DYNAMIC_RESOLUTION": "0",
                "MSAA": "1",
            ]
        case .medium:
            values = [
                "METALFX": "1",
                "METALFX_SCALE": "0.67",
                "AGGRESSIVE_OPTIMIZATION": "1",
                "DISTORTION_QUALITY": "1",
                "MASK_QUALITY": "1",
                "DYNAMIC_RESOLUTION": "0",
                "MSAA": "1",
            ]
        case .high:
            values = [
                "METALFX": "0",
                "METALFX_SCALE": "0.75",
                "AGGRESSIVE_OPTIMIZATION": "0",
                "DISTORTION_QUALITY": "0",
                "MASK_QUALITY": "0",
                "DYNAMIC_RESOLUTION": "0",
                "MSAA": "1",
            ]
        case .ultra:
            values = [
                "METALFX": "0",
                "METALFX_SCALE": "1.0",
                "AGGRESSIVE_OPTIMIZATION": "0",
                "DISTORTION_QUALITY": "0",
                "MASK_QUALITY": "0",
                "DYNAMIC_RESOLUTION": "0",
                "MSAA": "1",
            ]
        }
        var environment: [String: String] = [:]
        setProviderEnvironmentValue(suffix: "QUALITY", value: quality.rawValue, in: &environment)
        for (suffix, value) in values {
            setProviderEnvironmentValue(suffix: suffix, value: value, in: &environment)
        }
        return environment
    }

    static func providerSceneQualityEnvironment(
        for options: SceneQualityOptions
    ) -> [String: String] {
        var environment: [String: String] = [:]
        let values = [
            "MSAA": String(options.antiAliasing.sampleCount),
            "POST_PROCESSING": options.postProcessing ? "1" : "0",
            // The provider checks the authored HDR flag for each loaded scene,
            // including live replacements in the same process.
            "HDR_POST_PROCESSING": options.postProcessing ? "1" : "0",
            "TEXTURE_MAX_DIMENSION": String(options.textureQuality.maximumDimension),
            "SHADOWS": options.shadows ? "1" : "0",
            "VOLUMETRIC_LIGHTING": options.volumetricLighting ? "1" : "0",
            "REFLECTIONS": options.reflections ? "1" : "0",
        ]
        for (suffix, value) in values {
            setProviderEnvironmentValue(suffix: suffix, value: value, in: &environment)
        }
        return environment
    }

    static func providerResolutionEnvironment(
        for resolution: RenderResolutionScale
    ) -> [String: String] {
        let usesFixedUpscale = resolution != .native && resolution != .automatic
        let values = [
            "METALFX": usesFixedUpscale ? "1" : "0",
            "METALFX_SCALE": String(resolution.factor),
            "DYNAMIC_RESOLUTION": resolution == .automatic ? "1" : "0",
        ]
        var environment: [String: String] = [:]
        for (suffix, value) in values {
            setProviderEnvironmentValue(suffix: suffix, value: value, in: &environment)
        }
        return environment
    }

    static func providerBatteryEnvironment(
        for limits: BatteryRenderLimits,
        base: [String: String]
    ) -> [String: String] {
        var overrides: [String: String] = [:]
        if let fps = base["SCENE_GUI_MAX_FPS"].flatMap(Int.init) {
            overrides["SCENE_GUI_MAX_FPS"] = String(limits.limitFrameRate(fps))
        }
        let baseScale = base["KEIRA_SCENE_METALFX_SCALE"].flatMap(Double.init) ?? 1
        if limits.resolutionScale != .automatic, limits.resolutionScale.factor < baseScale {
            overrides.merge(
                providerResolutionEnvironment(for: limits.resolutionScale),
                uniquingKeysWith: { _, capped in capped }
            )
        }
        return overrides
    }

    private static func setProviderEnvironmentValue(
        suffix: String,
        value: String,
        in environment: inout [String: String]
    ) {
        environment["KEIRA_SCENE_\(suffix)"] = value
    }

    private func makeStatusFileURL() throws -> URL {
        let statusDirectoryURL = storagePaths.sceneStatusDirectory
        try fileManager.createDirectory(at: statusDirectoryURL, withIntermediateDirectories: true)
        return statusDirectoryURL.appendingPathComponent(
            "status-\(UUID().uuidString).json",
            isDirectory: false
        )
    }

    private func makeFallbackSnapshotFileURL() throws -> URL {
        let directoryURL = storagePaths.systemWallpaperSnapshotsDirectory.standardizedFileURL
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let values = try directoryURL.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw SceneRuntimeError.launchFailed(
                "Keira's system-wallpaper cache is not a safe directory"
            )
        }
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )
        return directoryURL.appendingPathComponent(
            ".scene-first-frame-\(UUID().uuidString).png",
            isDirectory: false
        )
    }

    private func resetFallbackSnapshot(at url: URL) {
        let rootURL = storagePaths.systemWallpaperSnapshotsDirectory.standardizedFileURL
        let candidateURL = url.standardizedFileURL
        guard candidateURL.deletingLastPathComponent() == rootURL,
              candidateURL.lastPathComponent.hasPrefix(".scene-first-frame-"),
              candidateURL.pathExtension.lowercased() == "png" else { return }
        _ = unlink(candidateURL.path)
    }

    private func consumeFallbackSnapshot(from configuration: LaunchConfiguration) {
        if providerCapabilities.contains("async-snapshot-v1"),
           configuration.environment["KEIRA_SCENE_ASYNC_SNAPSHOT"] == "1" {
            let root = storagePaths.systemWallpaperSnapshotsDirectory
            let url = configuration.fallbackSnapshotURL
            // Per-switch names let superseded jobs safely reap their own
            // late publications without ever accepting the next frame.
            // Secondary displays still reap their unique files, but only the
            // primary supplies the system fallback. Avoid retaining large PNGs
            // for every active display.
            let needsImage = configuration.environment["KEIRA_SCENE_DISPLAY_ID"] == nil
            pendingSnapshot = Task.detached(priority: .utility) {
                for _ in 0..<100 {
                    if FileManager.default.fileExists(atPath: url.path) {
                        let data = needsImage ? Self.validatedRendererSnapshotData(at: url, allowedRoot: root) : nil
                        _ = unlink(url.path)
                        return data
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return nil
            }
            return
        }
        let data = Self.validatedRendererSnapshotData(
            at: configuration.fallbackSnapshotURL,
            allowedRoot: storagePaths.systemWallpaperSnapshotsDirectory,
            fileManager: fileManager
        )
        resetFallbackSnapshot(at: configuration.fallbackSnapshotURL)
        if let data {
            lastRenderedSnapshotData = data
        }
    }

    /// Accept only one bounded, fully decodable image written to the exact
    /// app-owned capture directory. A renderer bug or replaced cache node must
    /// never turn the first-frame handoff into an arbitrary file read.
    nonisolated static func validatedRendererSnapshotData(
        at url: URL,
        allowedRoot: URL,
        fileManager: FileManager = .default
    ) -> Data? {
        let rootURL = allowedRoot.standardizedFileURL
        let candidateURL = url.standardizedFileURL
        guard candidateURL.deletingLastPathComponent() == rootURL,
              candidateURL.pathExtension.lowercased() == "png",
              let rootValues = try? rootURL.resourceValues(forKeys: [
                  .isDirectoryKey,
                  .isSymbolicLinkKey,
              ]),
              rootValues.isDirectory == true,
              rootValues.isSymbolicLink != true,
              let values = try? candidateURL.resourceValues(forKeys: [
                  .isRegularFileKey,
                  .isSymbolicLinkKey,
                  .fileSizeKey,
              ]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let byteCount = values.fileSize,
              byteCount > 0,
              byteCount <= 128 * 1_024 * 1_024,
              fileManager.fileExists(atPath: candidateURL.path),
              let data = try? Data(contentsOf: candidateURL, options: [.mappedIfSafe]),
              data.count == byteCount,
              let source = CGImageSourceCreateWithData(data as CFData, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                  as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0,
              height.intValue > 0,
              width.intValue <= 16_384,
              height.intValue <= 16_384,
              Int64(width.intValue) * Int64(height.intValue) <= 67_108_864,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) != nil
        else { return nil }
        return Data(data)
    }

    private func isSafeEnvironmentIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
    }

    private func environmentString(for value: JSONValue) -> String {
        switch value {
        case .string(let string): return string
        case .number(let number):
            // Scene combo conditions match the option token exactly.
            if let integer = Int64(exactly: number) { return String(integer) }
            return String(number)
        case .bool(let bool): return bool ? "true" : "false"
        case .null: return ""
        case .array, .object:
            guard let data = try? JSONEncoder().encode(value),
                  let string = String(data: data, encoding: .utf8) else {
                return ""
            }
            return string
        }
    }

    private func makeLogFileURL(launchIdentifier: String) throws -> URL {
        guard UUID(uuidString: launchIdentifier) != nil else {
            throw SceneRuntimeError.launchFailed("the Scene log identifier is invalid")
        }
        let directoryURL = storagePaths.sceneRuntimeLogsDirectory
        try fileManager.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let values = try directoryURL.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw SceneRuntimeError.launchFailed("Keira's Scene log directory is not safe")
        }
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )
        pruneProviderLogs(in: directoryURL, reservingOneFile: true)
        return storagePaths.sceneRuntimeLogURL(launchIdentifier: launchIdentifier)
    }

    private func pruneProviderLogs(in directoryURL: URL, reservingOneFile: Bool) {
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }
        let logs = entries.compactMap { url -> (URL, Date)? in
            guard url.lastPathComponent.hasPrefix("scene-runtime-"),
                  url.pathExtension == "log",
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }
        let projectedCount = logs.count + (reservingOneFile ? 1 : 0)
        let removalCount = max(0, projectedCount - Self.retainedProviderLogCount)
        guard removalCount > 0 else { return }
        let removable = logs
            .filter { !Self.activeProviderLogPaths.contains($0.0.standardizedFileURL.path) }
            .sorted { $0.1 < $1.1 }
            .prefix(removalCount)
        for (url, _) in removable {
            try? fileManager.removeItem(at: url)
        }
    }

    private func makeLogFileHandle(at logURL: URL) throws -> FileHandle {
        let logDirectoryURL = logURL.deletingLastPathComponent()
        guard logDirectoryURL.standardizedFileURL
            == storagePaths.sceneRuntimeLogsDirectory.standardizedFileURL else {
            throw SceneRuntimeError.launchFailed("the Scene log path escaped its managed directory")
        }
        if !fileManager.fileExists(atPath: logURL.path) {
            guard fileManager.createFile(
                atPath: logURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw SceneRuntimeError.launchFailed("the Scene log could not be created")
            }
        }
        let values = try logURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw SceneRuntimeError.launchFailed("the Scene log is not a safe regular file")
        }
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.truncate(atOffset: 0)
        return handle
    }
}
