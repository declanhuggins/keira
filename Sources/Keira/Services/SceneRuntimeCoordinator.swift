import Foundation

/// Owns one provider process per Scene output. A provider never moves its
/// CAMetalLayer between displays, which keeps drawable scale, IOSurface
/// ownership, readiness tokens, and process lifecycle independent.
@MainActor
final class SceneRuntimeCoordinator {
    private let primary: SceneRuntimeManager
    private var displays: [String: SceneRuntimeManager] = [:]
    private var primaryTargetIdentifier: String?
    private var primarySpansDisplays = false
    private var screenLocked = false
    private var sharesMedia = false
    private var batteryRenderLimits: BatteryRenderLimits?

    var onRuntimeFailure: ((Error) -> Void)? {
        didSet {
            primary.onRuntimeFailure = onRuntimeFailure
            displays.values.forEach { $0.onRuntimeFailure = onRuntimeFailure }
        }
    }

    init(primary: SceneRuntimeManager = SceneRuntimeManager()) {
        self.primary = primary
    }

    var isRunning: Bool { primary.isRunning || displays.values.contains(where: \.isRunning) }
    var supportsLiveUserProperties: Bool { primary.supportsLiveUserProperties }
    var permitsNativeSceneRoute: Bool { primary.permitsNativeSceneRoute }

    var resourceSources: [SceneResourceSource] {
        var sources: [SceneResourceSource] = []
        forEach { manager in
            if let source = manager.resourceSource { sources.append(source) }
        }
        return sources
    }

    func availability(
        runtimePath: String,
        assetsPath: String,
        customLibraryRoots: [URL]
    ) -> SceneRuntimeAvailability {
        primary.availability(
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
        sceneQualityOptions: SceneQualityOptions,
        renderResolutionScale: RenderResolutionScale,
        scaling: WallpaperScaling,
        muted: Bool,
        allowsInteraction: Bool,
        allowsAudioResponse: Bool,
        allowsSceneScripts: Bool,
        userProperties: [String: JSONValue],
        nativeWallpaperEntryID: String? = nil,
        targetDisplayIdentifiers: [String]? = nil,
        presentation: WallpaperPresentation = .default,
        spansDisplays: Bool = false
    ) async throws {
        let targets = targetDisplayIdentifiers ?? []
        if targets.isEmpty {
            primaryTargetIdentifier = nil
            primarySpansDisplays = spansDisplays
            try await apply(
                project: project,
                to: primary,
                displayIdentifier: nil,
                nativeWallpaperEntryID: nativeWallpaperEntryID,
                runtimePath: runtimePath,
                assetsPath: assetsPath,
                customLibraryRoots: customLibraryRoots,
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
                presentation: presentation,
                spansDisplays: spansDisplays
            )
            return
        }

        primarySpansDisplays = false
        primaryTargetIdentifier = nil
        let primaryIdentifier = ConnectedDisplayDescriptor.current.first(where: \.isPrimary)?.id
        for identifier in targets {
            let isPrimary = identifier == primaryIdentifier
            let manager = isPrimary ? primary : manager(for: identifier)
            if isPrimary { primaryTargetIdentifier = identifier }
            try await apply(
                project: project,
                to: manager,
                displayIdentifier: isPrimary ? nil : identifier,
                nativeWallpaperEntryID: nativeWallpaperEntryID,
                runtimePath: runtimePath,
                assetsPath: assetsPath,
                customLibraryRoots: customLibraryRoots,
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
                presentation: presentation,
                spansDisplays: false
            )
        }
    }

    func removeDisplay(_ identifier: String) {
        if primaryTargetIdentifier == identifier {
            primary.stopAndRelease()
            primaryTargetIdentifier = nil
        }
        displays.removeValue(forKey: identifier)?.stopAndRelease()
    }

    func reconcileDisplays(connectedIdentifiers: Set<String>) {
        for identifier in Array(displays.keys) where !connectedIdentifiers.contains(identifier) {
            removeDisplay(identifier)
        }
    }

    func displayTopologyDidChange() {
        forEach { $0.displayTopologyDidChange() }
    }

    func renderedSnapshot(for projectID: String) async -> Data? {
        await primary.renderedSnapshot(for: projectID)
    }

    func takeRenderedSnapshotData() -> Data? { primary.takeRenderedSnapshotData() }
    func play() { forEach { $0.play() } }
    func mute() { forEach { $0.mute() } }
    func pause() { forEach { $0.pause() } }
    func setMediaSharing(_ enabled: Bool) {
        sharesMedia = enabled
        forEach { $0.allowsMediaIntegration = enabled && !screenLocked }
    }
    func applyPlaybackPolicy(
        summaryAction: PlaybackPolicyAction,
        defaultAction: PlaybackPolicyAction,
        displayActions: [UInt32: PlaybackPolicyAction],
        batteryRenderLimits: BatteryRenderLimits? = nil,
        isScreenLocked: Bool = false
    ) {
        if screenLocked != isScreenLocked {
            screenLocked = isScreenLocked
            setMediaSharing(sharesMedia)
        }
        self.batteryRenderLimits = batteryRenderLimits
        primary.batteryRenderLimits = batteryRenderLimits
        let connectedDisplays = ConnectedDisplayDescriptor.current
        let primaryAction: PlaybackPolicyAction
        if primarySpansDisplays {
            primaryAction = summaryAction
        } else {
            let primaryDisplay = primaryTargetIdentifier.flatMap { identifier in
                connectedDisplays.first { $0.id == identifier }
            } ?? connectedDisplays.first(where: \.isPrimary)
            primaryAction = primaryDisplay.flatMap {
                displayActions[$0.runtimeDisplayID]
            } ?? defaultAction
        }
        // The primary display gets first choice. A paused or muted copy
        // does not prevent another visible display from playing the track.
        var audio = SceneAudioRouting(locked: isScreenLocked)
        primary.suppressesSceneAudio = audio.suppress(primary.configuredProjectID, action: primaryAction)
        apply(isScreenLocked && !primary.hasNativeWallpaperSurface ? .stopAndRelease : primaryAction, to: primary)
        primary.reconcileLockPresentation(locked: isScreenLocked)

        for (identifier, manager) in displays.sorted(by: { $0.key < $1.key }) {
            manager.batteryRenderLimits = batteryRenderLimits
            let action = connectedDisplays.first { $0.id == identifier }.flatMap {
                displayActions[$0.runtimeDisplayID]
            } ?? defaultAction
            manager.suppressesSceneAudio = audio.suppress(manager.configuredProjectID, action: action)
            apply(isScreenLocked && !manager.hasNativeWallpaperSurface ? .stopAndRelease : action, to: manager)
            manager.reconcileLockPresentation(locked: isScreenLocked)
        }
    }
    func setUserMuted(_ resolve: (String?) -> Bool) {
        forEach { $0.setUserMuted(resolve($0.configuredProjectID)) }
    }
    func applyUserProperties(_ properties: [String: JSONValue], for project: WallpaperProject) -> Bool {
        var accepted = true
        forEach { manager in
            guard manager.configuredProjectID == project.id else { return }
            if !manager.applyUserProperties(properties), manager.isRunning { accepted = false }
        }
        return accepted
    }
    @discardableResult
    func applyPresentation(
        _ presentation: WallpaperPresentation,
        muted: Bool,
        for project: WallpaperProject
    ) -> Bool {
        var accepted = true
        forEach { manager in
            guard manager.configuredProjectID == project.id else { return }
            if !manager.applyPresentation(presentation), manager.isRunning { accepted = false }
            manager.setUserMuted(muted)
        }
        return accepted
    }
    func suspendAndRelease() { forEach { $0.suspendAndRelease() } }
    func stopAndRelease() {
        primary.stopAndRelease()
        displays.values.forEach { $0.stopAndRelease() }
        displays.removeAll()
        primaryTargetIdentifier = nil
        primarySpansDisplays = false
    }

    private func manager(for identifier: String) -> SceneRuntimeManager {
        if let existing = displays[identifier] { return existing }
        let manager = SceneRuntimeManager()
        manager.allowsMediaIntegration = sharesMedia && !screenLocked
        manager.onRuntimeFailure = onRuntimeFailure
        manager.batteryRenderLimits = batteryRenderLimits
        displays[identifier] = manager
        return manager
    }

    private func forEach(_ operation: (SceneRuntimeManager) -> Void) {
        operation(primary)
        displays.values.forEach(operation)
    }

    private func apply(
        _ action: PlaybackPolicyAction,
        to manager: SceneRuntimeManager
    ) {
        switch action {
        case .play: manager.play()
        case .mute: manager.mute()
        case .pause: manager.pause()
        case .stopAndRelease: manager.suspendAndRelease()
        }
    }

    private func apply(
        project: WallpaperProject,
        to manager: SceneRuntimeManager,
        displayIdentifier: String?,
        nativeWallpaperEntryID: String?,
        runtimePath: String,
        assetsPath: String,
        customLibraryRoots: [URL],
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
        presentation: WallpaperPresentation,
        spansDisplays: Bool
    ) async throws {
        // A new provider can present a frame before the next policy pass.
        let otherOutputs = [primary] + Array(displays.values)
        manager.suppressesSceneAudio = screenLocked || otherOutputs.contains {
            $0 !== manager && $0.isRunning && !$0.suppressesSceneAudio && $0.configuredProjectID == project.id
        }
        try await manager.apply(
            project: project,
            runtimePath: runtimePath,
            assetsPath: assetsPath,
            customLibraryRoots: customLibraryRoots,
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
            spansDisplays: spansDisplays
        )
    }
}

struct SceneAudioRouting {
    let locked: Bool
    private var audible: Set<String> = []

    init(locked: Bool) { self.locked = locked }

    mutating func suppress(_ projectID: String?, action: PlaybackPolicyAction) -> Bool {
        if locked { return true }
        guard action == .play, let projectID else { return false }
        return !audible.insert(projectID).inserted
    }
}
