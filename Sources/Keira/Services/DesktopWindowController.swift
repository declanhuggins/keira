import AppKit
import CoreGraphics

@MainActor
final class DesktopWindowController {
    private struct ActiveWallpaper {
        var project: WallpaperProject
        var scaling: WallpaperScaling
        var frameRate: Int
        var muted: Bool
        var renderResolutionScale: RenderResolutionScale
        var displayMode: WallpaperDisplayMode
        var allowsInteraction: Bool
        var allowsAudioResponse: Bool
        var allowsMediaIntegration: Bool
        var userProperties: [String: JSONValue]
        var presentation: WallpaperPresentation
    }

    private var windows: [CGDirectDisplayID: DesktopWallpaperWindow] = [:]
    private var activeWallpaper: ActiveWallpaper?
    private var displayWallpapers: [String: ActiveWallpaper] = [:]
    /// Summary action is used when one renderer spans the whole desktop.
    private var desiredPlaybackAction: PlaybackPolicyAction = .play
    private var defaultPlaybackAction: PlaybackPolicyAction = .play
    private var displayPlaybackActions: [CGDirectDisplayID: PlaybackPolicyAction] = [:]
    private var batteryRenderLimits: BatteryRenderLimits?
    /// AppKit also posts screen notifications when the wallpaper targets
    /// haven't moved. Recreating the windows in that case restarts playback.
    private struct Output: Equatable {
        let id: CGDirectDisplayID?
        let stableID: String?
        let frame: CGRect
        let scale: CGFloat
        let refreshRate: Int
        let primary: Bool
    }

    private static func currentOutputs() -> [Output] {
        NSScreen.screens.enumerated().map { index, screen in
            Output(id: screen.directDisplayID, stableID: screen.stableDisplayIdentifier,
                   frame: screen.frame, scale: screen.backingScaleFactor,
                   refreshRate: screen.maximumFramesPerSecond, primary: index == 0)
        }.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
    }

    private var outputs = DesktopWindowController.currentOutputs()
    private var screenObserver: NSObjectProtocol?
    private var interactionMonitor: Any?
    private var lastForwardedMoveTime: TimeInterval = 0
    var onRendererFailure: ((Error) -> Void)?
    var onRendererRebuildFailure: ((Error) -> Void)?
    var onScreenParametersChanged: (() -> Void)?

    /// Keep window creation and renderer layout testable without ordering
    /// a test process's opaque desktop window over the user's wallpaper.
    private let presentWindow: @MainActor (NSWindow) -> Void

    init(presentWindow: @escaping @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() }) {
        self.presentWindow = presentWindow
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let outputs = Self.currentOutputs()
                guard outputs != self.outputs else { return }
                self.outputs = outputs
                self.rebuildWindows()
                self.onScreenParametersChanged?()
            }
        }
    }

    func apply(
        project: WallpaperProject,
        scaling: WallpaperScaling,
        frameRate: Int,
        muted: Bool,
        renderResolutionScale: RenderResolutionScale,
        displayMode: WallpaperDisplayMode,
        allowsInteraction: Bool,
        userProperties: [String: JSONValue],
        presentation: WallpaperPresentation,
        allowsAudioResponse: Bool = false,
        allowsMediaIntegration: Bool = false
    ) throws {
        let proposedWallpaper = ActiveWallpaper(
            project: project,
            scaling: scaling,
            frameRate: frameRate,
            muted: muted,
            renderResolutionScale: renderResolutionScale,
            displayMode: displayMode,
            allowsInteraction: allowsInteraction,
            allowsAudioResponse: allowsAudioResponse,
            allowsMediaIntegration: allowsMediaIntegration,
            userProperties: userProperties,
            presentation: presentation
        )
        try rebuildWindowsThrowing(using: proposedWallpaper)
    }

    func apply(
        project: WallpaperProject,
        scaling: WallpaperScaling,
        frameRate: Int,
        muted: Bool,
        renderResolutionScale: RenderResolutionScale,
        toDisplay identifier: String,
        allowsInteraction: Bool,
        userProperties: [String: JSONValue],
        presentation: WallpaperPresentation,
        allowsAudioResponse: Bool = false,
        allowsMediaIntegration: Bool = false
    ) throws {
        var proposedAssignments = displayWallpapers
        proposedAssignments[identifier] = ActiveWallpaper(
            project: project,
            scaling: scaling,
            frameRate: frameRate,
            muted: muted,
            renderResolutionScale: renderResolutionScale,
            displayMode: .allDisplays,
            allowsInteraction: allowsInteraction,
            allowsAudioResponse: allowsAudioResponse,
            allowsMediaIntegration: allowsMediaIntegration,
            userProperties: userProperties,
            presentation: presentation
        )
        try rebuildWindowsThrowing(
            using: activeWallpaper,
            displayWallpapers: proposedAssignments
        )
    }

    func removeDisplayWallpaper(for identifier: String) throws {
        var proposedAssignments = displayWallpapers
        proposedAssignments.removeValue(forKey: identifier)
        try rebuildWindowsThrowing(using: activeWallpaper, displayWallpapers: proposedAssignments)
    }

    func play() {
        setGlobalPlaybackAction(.play)
        if windows.isEmpty, activeWallpaper != nil {
            do {
                try rebuildWindowsThrowing()
            } catch {
                handleRendererFailure(error)
                return
            }
        }
        windows.values.forEach {
            $0.rendererHost.setMuted($0.userMuted)
            $0.rendererHost.play()
        }
    }

    func mute() {
        setGlobalPlaybackAction(.mute)
        if windows.isEmpty, activeWallpaper != nil {
            do {
                try rebuildWindowsThrowing()
            } catch {
                handleRendererFailure(error)
                return
            }
        }
        windows.values.forEach {
            $0.rendererHost.setMuted(true)
            $0.rendererHost.play()
        }
    }

    func pause() {
        setGlobalPlaybackAction(.pause)
        if windows.isEmpty, activeWallpaper != nil {
            do {
                try rebuildWindowsThrowing()
            } catch {
                handleRendererFailure(error)
                return
            }
        }
        windows.values.forEach { $0.rendererHost.pause() }
    }

    /// Applies display-local visibility and fullscreen policy while leaving
    /// renderers on unaffected displays running.
    func applyPlaybackPolicy(
        summaryAction: PlaybackPolicyAction,
        defaultAction: PlaybackPolicyAction,
        displayActions: [UInt32: PlaybackPolicyAction],
        batteryRenderLimits: BatteryRenderLimits? = nil,
        isScreenLocked: Bool = false
    ) {
        let previousSummaryAction = desiredPlaybackAction
        let previousDefaultAction = self.defaultPlaybackAction
        let previousDisplayActions = displayPlaybackActions
        desiredPlaybackAction = isScreenLocked ? .stopAndRelease : summaryAction
        self.defaultPlaybackAction = isScreenLocked ? .stopAndRelease : defaultAction
        displayPlaybackActions = isScreenLocked ? [:] : displayActions
        self.batteryRenderLimits = batteryRenderLimits

        let mode = activeWallpaper?.displayMode ?? .primaryDisplay
        let needsReleasedDisplayRestored = NSScreen.screens.compactMap(\.directDisplayID).contains {
            let oldAction = playbackAction(
                for: $0,
                mode: mode,
                summaryAction: previousSummaryAction,
                defaultAction: previousDefaultAction,
                displayActions: previousDisplayActions
            )
            return oldAction == .stopAndRelease
                && playbackAction(for: $0, mode: mode) != .stopAndRelease
        }

        if needsReleasedDisplayRestored {
            do {
                try restoreReleasedRendererWindowsThrowing()
            } catch {
                handleRendererFailure(error)
                return
            }
        } else if windows.isEmpty && hasConfiguredWallpaper {
            do {
                try rebuildWindowsThrowing()
                return
            } catch {
                handleRendererFailure(error)
                return
            }
        }

        do {
            try rebuildPlayingWindowsWithChangedRenderLimits()
        } catch {
            onRendererRebuildFailure?(error)
        }

        var releasedDisplayIDs: [CGDirectDisplayID] = []
        for (displayID, window) in windows {
            let action = playbackAction(for: displayID, mode: mode)
            applyPlaybackAction(action, to: window)
            if action == .stopAndRelease { releasedDisplayIDs.append(displayID) }
        }
        releasedDisplayIDs.forEach { windows.removeValue(forKey: $0) }
        updateInteractionMonitor()
    }

    func setMuted(_ muted: Bool) {
        // Keep the stored choices in sync for windows released by playback policy.
        if let wallpaper = activeWallpaper {
            activeWallpaper?.muted = wallpaper.presentation.audioMuted(defaultMuted: muted)
        }
        for (id, wallpaper) in displayWallpapers {
            displayWallpapers[id]?.muted = wallpaper.presentation.audioMuted(defaultMuted: muted)
        }
        for target in rendererTargets(using: activeWallpaper, displayWallpapers: displayWallpapers) {
            guard let window = windows[target.displayID] else { continue }
            window.userMuted = target.wallpaper.muted
            let action = playbackAction(
                for: target.displayID,
                mode: activeWallpaper?.displayMode ?? .primaryDisplay
            )
            window.rendererHost.setMuted(window.userMuted || action == .mute)
        }
    }

    func setAllowsInteraction(_ allowsInteraction: Bool) {
        activeWallpaper?.allowsInteraction = allowsInteraction
        updateInteractionMonitor()
    }

    func applyUserProperties(_ properties: [String: JSONValue], projectID: String) {
        // A WebKit read grant belongs to a navigation. Rebuild when any
        // selection changes, including bulk reset and display assignments.
        func needsNewReadRoot(_ wallpaper: ActiveWallpaper) -> Bool {
            guard wallpaper.project.id == projectID, wallpaper.project.kind == .web else { return false }
            return wallpaper.project.properties.contains { property in
                switch property.kind {
                case .file, .directory, .texture:
                    return properties[property.id] != wallpaper.userProperties[property.id]
                default: return false
                }
            }
        }
        if activeWallpaper.map(needsNewReadRoot) == true || displayWallpapers.values.contains(where: needsNewReadRoot) {
            var active = activeWallpaper
            var displays = displayWallpapers
            if active?.project.id == projectID { active?.userProperties = properties }
            for (id, wallpaper) in displayWallpapers where wallpaper.project.id == projectID {
                displays[id]?.userProperties = properties
            }
            do {
                try rebuildWindowsThrowing(using: active, displayWallpapers: displays)
            } catch {
                onRendererRebuildFailure?(error)
            }
            return
        }
        updateConfiguredWallpapers(for: projectID) { $0.userProperties = properties }
        for window in windows.values where window.projectID == projectID {
            window.rendererHost.applyUserProperties(properties)
        }
    }

    func applyPresentation(_ presentation: WallpaperPresentation, muted: Bool, projectID: String) {
        updateConfiguredWallpapers(for: projectID) {
            $0.presentation = presentation
            $0.scaling = presentation.scaling
            $0.muted = muted
        }
        for window in windows.values where window.projectID == projectID {
            let action = playbackAction(
                for: window.displayID,
                mode: activeWallpaper?.displayMode ?? .primaryDisplay
            )
            window.userMuted = muted
            window.rendererHost.setMuted(muted || action == .mute)
            window.rendererHost.applyPresentation(presentation)
        }
    }

    private func updateConfiguredWallpapers(for projectID: String, update: (inout ActiveWallpaper) -> Void) {
        if var wallpaper = activeWallpaper, wallpaper.project.id == projectID {
            update(&wallpaper)
            activeWallpaper = wallpaper
        }
        for (identifier, wallpaper) in displayWallpapers where wallpaper.project.id == projectID {
            var updated = wallpaper
            update(&updated)
            displayWallpapers[identifier] = updated
        }
    }

    /// Captures the primary live renderer without using Screen Recording. WebKit
    /// owns its composited pixels, so asking the renderer directly avoids other
    /// windows, the cursor, and permission-dependent CGWindow captures.
    func captureRepresentativeImageData() async -> Data? {
        let primaryDisplayID = NSScreen.screens.first?.directDisplayID
        let host = primaryDisplayID.flatMap { windows[$0]?.rendererHost }
            ?? windows.values.first?.rendererHost
        return await host?.captureRepresentativeImageData()
    }

    func stopAndRelease() {
        setGlobalPlaybackAction(.stopAndRelease)
        activeWallpaper = nil
        displayWallpapers.removeAll()
        releaseRendererWindows()
    }

    func suspendAndRelease() {
        setGlobalPlaybackAction(.stopAndRelease)
        releaseRendererWindows()
    }

    private var hasConfiguredWallpaper: Bool {
        activeWallpaper != nil || !displayWallpapers.isEmpty
    }

    private func setGlobalPlaybackAction(_ action: PlaybackPolicyAction) {
        desiredPlaybackAction = action
        defaultPlaybackAction = action
        displayPlaybackActions.removeAll()
    }

    private func playbackAction(
        for displayID: CGDirectDisplayID,
        mode: WallpaperDisplayMode
    ) -> PlaybackPolicyAction {
        playbackAction(
            for: displayID,
            mode: mode,
            summaryAction: desiredPlaybackAction,
            defaultAction: defaultPlaybackAction,
            displayActions: displayPlaybackActions
        )
    }

    private func playbackAction(
        for displayID: CGDirectDisplayID,
        mode: WallpaperDisplayMode,
        summaryAction: PlaybackPolicyAction,
        defaultAction: PlaybackPolicyAction,
        displayActions: [CGDirectDisplayID: PlaybackPolicyAction]
    ) -> PlaybackPolicyAction {
        guard mode != .spanDisplays else { return summaryAction }
        return displayActions[displayID] ?? defaultAction
    }

    private func applyPlaybackAction(
        _ action: PlaybackPolicyAction,
        to window: DesktopWallpaperWindow
    ) {
        switch action {
        case .play:
            window.rendererHost.setMuted(window.userMuted)
            window.rendererHost.play()
        case .mute:
            window.rendererHost.setMuted(true)
            window.rendererHost.play()
        case .pause:
            window.rendererHost.pause()
        case .stopAndRelease:
            window.rendererHost.stopAndRelease()
            window.orderOut(nil)
            window.close()
        }
    }

    private func releaseRendererWindows() {
        windows.values.forEach { window in
            window.rendererHost.stopAndRelease()
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        updateInteractionMonitor()
    }

    func setWebMediaIntegration(_ enabled: Bool) {
        activeWallpaper?.allowsMediaIntegration = enabled
        for id in displayWallpapers.keys { displayWallpapers[id]?.allowsMediaIntegration = enabled }
        for window in windows.values { window.rendererHost.setWebMediaIntegration(enabled) }
    }

    private func rebuildWindows() {
        do {
            try rebuildWindowsThrowing()
        } catch {
            // A screen-topology rebuild uses the same staged transaction as an
            // explicit Apply. Its synchronous failure leaves the active state
            // and every live host untouched. Keep this separate from a terminal
            // renderer failure: the terminal callback clears WallpaperStore's
            // applied state, which would orphan the last-known-good windows we
            // deliberately retained here.
            onRendererRebuildFailure?(error)
        }
    }

    private func handleRendererFailure(_ error: Error) {
        stopAndRelease()
        onRendererFailure?(error)
    }

    private func rebuildWindowsThrowing() throws {
        try rebuildWindowsThrowing(using: activeWallpaper, displayWallpapers: displayWallpapers)
    }

    private func rebuildWindowsThrowing(using proposedWallpaper: ActiveWallpaper) throws {
        try rebuildWindowsThrowing(
            using: Optional(proposedWallpaper),
            displayWallpapers: displayWallpapers
        )
    }

    private func rebuildWindowsThrowing(
        using proposedWallpaper: ActiveWallpaper?,
        displayWallpapers proposedDisplayWallpapers: [String: ActiveWallpaper]
    ) throws {
        let mode = proposedWallpaper?.displayMode ?? .primaryDisplay
        let targets = rendererTargets(
            using: proposedWallpaper,
            displayWallpapers: proposedDisplayWallpapers
        )
        let playbackTargets = targets.filter {
            playbackAction(for: $0.displayID, mode: mode) != .stopAndRelease
        }
        try DesktopRendererApplyTransaction.perform(
            proposedState: (proposedWallpaper, proposedDisplayWallpapers),
            targets: playbackTargets,
            buildCandidate: { [self] target in
                try makeRenderer(
                    for: target.wallpaper,
                    target: target,
                    playbackAction: playbackAction(for: target.displayID, mode: mode)
                )
            },
            discardCandidate: { renderer in
                renderer.stopAndRelease()
            },
            commit: { [self] state, candidates in
                let liveDisplayIDs = Set(candidates.map(\.target.displayID))

                // Construction is now complete for every target. From here on,
                // host installation is nonthrowing, so the new configuration can
                // be committed without exposing a mixed old/new display set.
                activeWallpaper = state.0
                displayWallpapers = state.1
                for item in candidates {
                    installRenderer(item.candidate, for: item.target, mode: mode)
                }

                let staleDisplayIDs = windows.keys.filter { !liveDisplayIDs.contains($0) }
                for displayID in staleDisplayIDs {
                    guard let window = windows.removeValue(forKey: displayID) else { continue }
                    window.rendererHost.stopAndRelease()
                    window.close()
                }
                updateInteractionMonitor()
            }
        )
    }

    private func rendererTargets(
        using proposedWallpaper: ActiveWallpaper?,
        displayWallpapers proposedDisplayWallpapers: [String: ActiveWallpaper]
    ) -> [RendererTarget] {
        let mode = proposedWallpaper?.displayMode ?? .primaryDisplay
        if mode == .spanDisplays,
           let wallpaper = proposedWallpaper,
           let primary = NSScreen.screens.first,
           let displayID = primary.directDisplayID,
           let stableIdentifier = primary.stableDisplayIdentifier {
            let desktopFrame = NSScreen.screens.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            return [RendererTarget(
                displayID: displayID,
                stableIdentifier: stableIdentifier,
                screen: primary,
                frame: desktopFrame,
                wallpaper: wallpaper
            )]
        }

        var seenDisplayIDs = Set<CGDirectDisplayID>()
        let defaultScreens = Set(targetScreens(for: mode).compactMap(\.directDisplayID))
        return NSScreen.screens.compactMap { screen -> RendererTarget? in
            guard let displayID = screen.directDisplayID,
                  seenDisplayIDs.insert(displayID).inserted,
                  let stableIdentifier = screen.stableDisplayIdentifier else { return nil }
            let wallpaper: ActiveWallpaper? = if mode == .perDisplay {
                proposedDisplayWallpapers[stableIdentifier] ?? proposedWallpaper
            } else {
                defaultScreens.contains(displayID) ? proposedWallpaper : nil
            }
            guard let wallpaper else { return nil }
            return RendererTarget(
                displayID: displayID,
                stableIdentifier: stableIdentifier,
                screen: screen,
                frame: screen.frame,
                wallpaper: wallpaper
            )
        }
    }

    private func restoreReleasedRendererWindowsThrowing() throws {
        let mode = activeWallpaper?.displayMode ?? .primaryDisplay
        let missingTargets = rendererTargets(
            using: activeWallpaper,
            displayWallpapers: displayWallpapers
        ).filter {
            windows[$0.displayID] == nil
                && playbackAction(for: $0.displayID, mode: mode) != .stopAndRelease
        }

        for target in missingTargets {
            let action = playbackAction(for: target.displayID, mode: mode)
            let renderer = try makeRenderer(
                for: target.wallpaper,
                target: target,
                playbackAction: action
            )
            installRenderer(renderer, for: target, mode: mode)
        }
    }

    private func installRenderer(
        _ renderer: WallpaperRenderer,
        for target: RendererTarget,
        mode: WallpaperDisplayMode
    ) {
        let window = windows[target.displayID] ?? makeWindow(for: target.screen)
        let action = playbackAction(for: target.displayID, mode: mode)
        window.displayID = target.displayID
        window.projectID = target.wallpaper.project.id
        window.userMuted = target.wallpaper.muted
        window.renderSettings = renderSettings(for: target.wallpaper)
        if window.frame != target.frame {
            window.setFrame(target.frame, display: false, animate: false)
        }
        // Finder's desktop/icon surface sits above the wallpaper window, so
        // making this window mouse-active does not reliably deliver events.
        // Keep it passive and mirror desktop events through the global monitor.
        window.ignoresMouseEvents = true
        window.rendererHost.install(
            renderer,
            playing: action == .play || action == .mute,
            presentation: target.wallpaper.presentation
        )
        if action == .mute {
            window.rendererHost.setMuted(true)
        }
        window.contentView?.layoutSubtreeIfNeeded()
        presentWindow(window)
        windows[target.displayID] = window
    }

    /// Existing paused hosts retain their still frame. Refresh their limits
    /// when they resume, and prepare all affected replacements before commit.
    private func rebuildPlayingWindowsWithChangedRenderLimits() throws {
        let mode = activeWallpaper?.displayMode ?? .primaryDisplay
        let targets = rendererTargets(using: activeWallpaper, displayWallpapers: displayWallpapers)
            .filter { target in
                let action = playbackAction(for: target.displayID, mode: mode)
                guard action == .play || action == .mute,
                      let window = windows[target.displayID] else { return false }
                return window.renderSettings != renderSettings(for: target.wallpaper)
            }
        try DesktopRendererApplyTransaction.perform(
            proposedState: (),
            targets: targets,
            buildCandidate: { [self] target in
                try makeRenderer(
                    for: target.wallpaper,
                    target: target,
                    playbackAction: playbackAction(for: target.displayID, mode: mode)
                )
            },
            discardCandidate: { $0.stopAndRelease() },
            commit: { [self] _, candidates in
                for item in candidates {
                    installRenderer(item.candidate, for: item.target, mode: mode)
                }
            }
        )
    }

    private func renderSettings(for wallpaper: ActiveWallpaper) -> DesktopRenderSettings? {
        guard wallpaper.project.kind == .web else { return nil }
        return DesktopRenderSettings(
            frameRate: batteryRenderLimits?.limitFrameRate(wallpaper.frameRate) ?? wallpaper.frameRate,
            resolution: batteryRenderLimits?.limitResolution(wallpaper.renderResolutionScale)
                ?? wallpaper.renderResolutionScale
        )
    }

    private func updateInteractionMonitor() {
        let shouldMonitor = (activeWallpaper?.allowsInteraction == true
            || displayWallpapers.values.contains(where: \.allowsInteraction)) && !windows.isEmpty
        if !shouldMonitor {
            if let interactionMonitor {
                NSEvent.removeMonitor(interactionMonitor)
                self.interactionMonitor = nil
            }
            return
        }
        guard interactionMonitor == nil else { return }

        let mask: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .leftMouseDown,
            .leftMouseUp,
            .rightMouseDown,
            .rightMouseUp,
        ]
        interactionMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.forwardDesktopEvent(event)
            }
        }
    }

    private func forwardDesktopEvent(_ event: NSEvent) {
        let phase: DesktopPointerEvent.Phase
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            phase = .move
            // DOM mousemove is useful for Web parallax, but evaluating JS for
            // every high-resolution hardware sample can overwhelm WebKit.
            if event.timestamp - lastForwardedMoveTime < 1.0 / 60.0 { return }
            lastForwardedMoveTime = event.timestamp
        case .leftMouseDown: phase = .leftDown
        case .leftMouseUp: phase = .leftUp
        case .rightMouseDown: phase = .rightDown
        case .rightMouseUp: phase = .rightUp
        default: return
        }

        let screenPoint = NSEvent.mouseLocation
        guard let window = windows.values.first(where: { NSMouseInRect(screenPoint, $0.frame, false) })
        else { return }
        let action = playbackAction(
            for: window.displayID,
            mode: activeWallpaper?.displayMode ?? .primaryDisplay
        )
        guard action == .play || action == .mute,
              desktopIsUnobscured(atQuartzPoint: CGEvent(source: nil)?.location) else {
            return
        }

        let frame = window.frame
        guard frame.width > 0, frame.height > 0 else { return }
        let normalized = CGPoint(
            x: min(1, max(0, (screenPoint.x - frame.minX) / frame.width)),
            y: min(1, max(0, 1 - (screenPoint.y - frame.minY) / frame.height))
        )
        window.rendererHost.handleDesktopPointerEvent(
            DesktopPointerEvent(
                phase: phase,
                normalizedLocation: normalized,
                clickCount: max(1, event.clickCount),
                modifiers: event.modifierFlags
            )
        )
    }

    /// Global monitors observe clicks sent to other apps as well as Finder's
    /// desktop. Only mirror an event when no ordinary on-screen window covers
    /// the pointer, otherwise a click in another app would also click the
    /// wallpaper behind it.
    private func desktopIsUnobscured(atQuartzPoint point: CGPoint?) -> Bool {
        guard let point,
              let windowInfo = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
              ) as? [[CFString: Any]] else {
            return false
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in windowInfo {
            guard let layer = info[kCGWindowLayer] as? Int,
                  layer >= 0,
                  let alpha = info[kCGWindowAlpha] as? Double,
                  alpha > 0,
                  let boundsDictionary = info[kCGWindowBounds] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  bounds.contains(point) else {
                continue
            }
            if let ownerPID = info[kCGWindowOwnerPID] as? Int32, ownerPID == ownPID {
                continue
            }
            return false
        }
        return true
    }

    private func makeWindow(for screen: NSScreen) -> DesktopWallpaperWindow {
        let window = DesktopWallpaperWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        window.animationBehavior = .none
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        // Sit above the system wallpaper but immediately below Finder's desktop icons.
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.contentView = window.rendererHost
        return window
    }

    private func targetScreens(for displayMode: WallpaperDisplayMode) -> [NSScreen] {
        switch displayMode {
        case .allDisplays, .perDisplay:
            NSScreen.screens
        case .spanDisplays:
            Array(NSScreen.screens.prefix(1))
        case .primaryDisplay:
            Array(NSScreen.screens.prefix(1))
        }
    }

    private func makeRenderer(
        for wallpaper: ActiveWallpaper,
        target: RendererTarget,
        playbackAction: PlaybackPolicyAction
    ) throws -> WallpaperRenderer {
        guard let entryURL = wallpaper.project.entryURL else {
            throw WallpaperRendererError.missingEntryFile
        }

        switch wallpaper.project.kind {
        case .image:
            return try ImageWallpaperRenderer(
                url: entryURL, scaling: wallpaper.scaling,
                pictureMode: wallpaper.project.isDynamicPicture ? wallpaper.presentation.pictureMode : nil
            )
        case .video:
            let pixelSize = CGSize(
                width: target.frame.width * target.screen.backingScaleFactor * wallpaper.renderResolutionScale.factor,
                height: target.frame.height * target.screen.backingScaleFactor * wallpaper.renderResolutionScale.factor
            )
            return try VideoWallpaperRenderer(
                url: entryURL,
                scaling: wallpaper.scaling,
                muted: wallpaper.muted || playbackAction == .mute,
                preferredMaximumResolution: pixelSize,
                fallbackImageURL: wallpaper.project.previewURL,
                playbackFailureHandler: { [weak self] error in
                    self?.handleRendererFailure(error)
                }
            )
        case .web:
            let rendererSettings = renderSettings(for: wallpaper)
            return WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: wallpaper.project.directoryURL,
                frameRate: rendererSettings?.frameRate ?? wallpaper.frameRate,
                muted: wallpaper.muted || playbackAction == .mute,
                userProperties: wallpaper.userProperties,
                propertyDefinitions: wallpaper.project.properties,
                initialViewportSize: target.frame.size,
                contentScale: target.screen.backingScaleFactor
                    * (rendererSettings?.resolution.factor ?? wallpaper.renderResolutionScale.factor),
                supportsAudioResponse: wallpaper.project.supportsAudioResponse,
                systemAudioCaptureEnabled: wallpaper.allowsAudioResponse,
                mediaIntegrationEnabled: wallpaper.allowsMediaIntegration,
                webAccess: .shared,
                rendererFailureHandler: { [weak self] error in
                    self?.handleRendererFailure(error)
                }
            )
        case .scene, .application, .unknown:
            throw WallpaperRendererError.unsupportedType(wallpaper.project.kind.title)
        }
    }

    private struct RendererTarget {
        let displayID: CGDirectDisplayID
        let stableIdentifier: String
        let screen: NSScreen
        let frame: CGRect
        let wallpaper: ActiveWallpaper
    }
}

private struct DesktopRenderSettings: Equatable {
    var frameRate: Int
    var resolution: RenderResolutionScale
}

@MainActor
private final class DesktopWallpaperWindow: NSWindow {
    let rendererHost = RendererHostView(frame: .zero)
    var displayID: CGDirectDisplayID = 0
    var projectID: String?
    var userMuted = true
    var renderSettings: DesktopRenderSettings?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
