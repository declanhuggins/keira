import Foundation
import os
import QuartzCore

/// One persistent per-display rendering slot. Reused across acquires (Apple's
/// model): the `caContext`/`contextId`/`rootLayer` live for the display's lifetime
/// and only the `renderer`/`videoID` swap when the wallpaper changes — so the Agent
/// never drops the context on switch (no gray gap) and contexts never accumulate.
struct ActiveWallpaper: @unchecked Sendable {
    /// The CAContext owned by this extension. Live Scene entries hand the
    /// provider's context directly to WallpaperAgent, so they intentionally
    /// store nil here: invalidating a context owned by the provider would kill
    /// the Scene for every consumer.
    let caContext: AnyObject?
    let contextId: UInt32
    let rootLayer: CALayer
    var renderer: VideoRenderer?
    let displayID: UInt32?
    var videoID: String?
    /// Immutable filename of the media generation that actually reached this
    /// context. Updated only after a real first video frame or special content
    /// has been installed, never merely because metadata changed on disk.
    var mediaFilename: String? = nil
    /// Whether this context serves a preview surface (Settings picker / lock-screen
    /// prewarm) or the live desktop. Set from the acquire's `isPreview` flag and
    /// used by `hasLiveRenderer(onDisplay:isPreview:)` so a preview-first / desktop-
    /// second boot doesn't misclassify the desktop acquire as a switch (which would
    /// defer its reply and leave the desktop CALayerHost black).
    let isPreview: Bool
    /// True only after this slot has content that can actually be presented by the
    /// remote host. Video contexts begin false and become ready after their first
    /// decoded sample is enqueued; static and remote Scene surfaces are marked ready
    /// after their installation succeeds. This prevents a context shell from being
    /// advertised as a live wallpaper.
    var contentIsReady: Bool = false
    /// Whether WallpaperAgent currently owns an acquire for this surface. An XPC
    /// invalidate clears this immediately while the CAContext/renderers stay retained
    /// for the 15-second grace period. A verified re-acquire sets it again.
    var isHostActive: Bool = false
    /// True while a `VideoRenderer.create` is in flight for this slot. Prevents a
    /// second (e.g. preview) acquire from spinning up a *duplicate* renderer on the
    /// same rootLayer while the first acquire's async create hasn't populated
    /// `renderer` yet. Cleared when the renderer is set or the create fails.
    var videoStartup = WallpaperVideoStartup()
    var rendererPending: Bool { videoStartup.pending != nil }
    /// Extension-owned presenter for a provider IOSurface. Unlike a static
    /// CALayer.contents assignment, it submits real display-synchronized Metal
    /// presents so Scene frames repaint independently of window damage.
    var remoteSceneRenderer: RemoteSceneRenderer? = nil
    /// Exact provider session validated before `remoteSceneRenderer` was
    /// installed. Kept with the hosted context so the liveness receipt can
    /// acknowledge the entry/token/PID/surface tuple to the companion app.
    var remoteSceneSession: RemoteSceneSession? = nil
    /// Owned presentation wrapper. Renderers retain rootLayer; recovery replaces
    /// only the outer layer exported through the CAContext.
    var presentation: WallpaperPresentation? = nil
}

/// Identifies one hosted wallpaper SURFACE — a distinct `CAContext`/layer tree that
/// WallpaperAgent hosts in one `CALayerHost`. There is one per **WallpaperID UUID**,
/// i.e. one per Space, per lock-screen surface, and per Settings preview.
///
/// This used to be keyed by `displayID` alone (one shared context per display), on the
/// assumption that every consumer of a display hosts the same surface. That's wrong:
/// macOS keeps multiple Spaces' wallpaper surfaces (plus the lock screen) *live at once*,
/// each a separate WallpaperID with its own `acquire`, and a `CAContext` can only be
/// hosted in ONE `CALayerHost` at a time. Handing the same `contextId` to two Spaces made
/// the second steal the surface and the first go black (permanent on a space switch, a
/// transient flash during the desktop↔lock reveal). Keying by the WallpaperID UUID gives
/// each surface its own context, so none can steal another's. `displayID` is retained for
/// display-level fan-out (policy, per-display switch).
struct DisplayKey: Hashable {
    let displayID: UInt32
    let surfaceUUID: UUID
}

/// Immutable information needed to answer WallpaperAgent's snapshot request for
/// one specific surface. Snapshot requests arrive independently of `acquire`, so
/// they must resolve through the WallpaperID instead of the process-wide last
/// selection (which may belong to another Space, display, or an older wallpaper).
struct WallpaperSnapshotTarget: Sendable {
    let videoID: String?
    let pixelWidth: Int
    let pixelHeight: Int
}

final class WallpaperState: Sendable {
    static let shared = WallpaperState()

    private static let selectedVideoKey = "selectedVideoID"
    private static let selectionChangedNotification = "com.keiraengine.keira.wallpaper-extension.selectionChanged"

    private struct State: @unchecked Sendable {
        /// Persistent contexts keyed by display slot. Reused across acquires.
        var contexts: [DisplayKey: ActiveWallpaper] = [:]
        /// WallpaperID UUID → its surface key, learned at acquire. Lets `invalidate(UUID)`
        /// resolve which surface context to tear down. Each surface owns its context, so an
        /// invalidate tears down only that surface — no cross-surface interference.
        var keyForWallpaperUUID: [UUID: DisplayKey] = [:]
        var cacheDirectoryURL: URL?
        var currentVideoID: String? = UserDefaults.standard.string(forKey: WallpaperState.selectedVideoKey)
        var playbackContext = WallpaperPlaybackContext()
        var livenessRevision: UInt64 = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    private init() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        // Replace any receipt left by a previous extension process immediately.
        // A fresh process starts with an explicit zero-context state.
        publishHostLiveness()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard observer != nil else { return }
                Lifecycle.queue.async {
                    ActiveSelectionCoordinator.shared.applyCurrentSelection()
                }
            },
            Self.selectionChangedNotification as CFString,
            nil,
            .deliverImmediately,
        )
    }

    // MARK: - Context Management (persistent, reused per display)

    /// The existing persistent context for a display slot, if any.
    func context(for key: DisplayKey) -> ActiveWallpaper? {
        lock.withLock { $0.contexts[key] }
    }

    /// Install a freshly-created context for a display slot (first acquire).
    func installContext(_ suppliedContext: ActiveWallpaper, for key: DisplayKey) {
        dispatchPrecondition(condition: .onQueue(Lifecycle.queue))
        var context = suppliedContext
        if let remote = context.caContext as? CAContext {
            let presentation = WallpaperPresentation(contentRoot: context.rootLayer)
            context.presentation = presentation
            remote.layer = presentation.hostingRoot
            WallpaperSurfaceGeometry.layoutContent(context.rootLayer)
            CATransaction.flush()
        }
        if context.contentIsReady, context.mediaFilename == nil {
            context.mediaFilename = context.videoID.flatMap {
                VideoLibrary.shared.entry(for: $0)?.filename
            }
        }
        let installedContext = context
        lock.withLock { $0.contexts[key] = installedContext }
        if context.contentIsReady { refreshMediaFraming(for: key) }
        publishHostLiveness()
    }

    /// Refresh the receipt for a successful acquire that reused a retained
    /// context. The count may be unchanged, but the new timestamp proves this
    /// extension process has just served a live WallpaperAgent host.
    func recordContextReuse(for key: DisplayKey) {
        let exists = lock.withLock { state -> Bool in
            guard var context = state.contexts[key], context.contentIsReady else { return false }
            context.isHostActive = true
            state.contexts[key] = context
            return true
        }
        if exists {
            publishHostLiveness()
            enqueuePresentationRecovery(for: key, reason: "acquired")
        }
    }

    /// Stop advertising a retained context as hosted as soon as WallpaperAgent
    /// invalidates it. Its resources remain alive for the re-acquire grace period.
    func markContextUnhosted(for key: DisplayKey) {
        dispatchPrecondition(condition: .onQueue(Lifecycle.queue))
        context(for: key)?.presentation?.cancelRecovery()
        let changed = lock.withLock { state -> Bool in
            guard var context = state.contexts[key], context.isHostActive else { return false }
            context.isHostActive = false
            state.contexts[key] = context
            return true
        }
        if changed { publishHostLiveness() }
    }

    func isContextHosted(for key: DisplayKey) -> Bool {
        lock.withLock { state in
            state.contexts[key]?.isHostActive == true
        }
    }

    /// Atomically claim the right to create the renderer for a slot. Returns a token
    /// only if the slot has no usable renderer (or its renderer declared a terminal
    /// recovery failure) AND no create is already in flight — in which case it marks
    /// a create pending. A concurrent acquire gets nil and must not duplicate work.
    func claimRendererCreate(for key: DisplayKey) -> UUID? {
        lock.withLock { state in
            guard var context = state.contexts[key],
                  context.renderer == nil || !context.contentIsReady,
                  let claim = context.videoStartup.begin() else { return nil }
            state.contexts[key] = context
            return claim
        }
    }

    func clearRendererPending(for key: DisplayKey, claim: UUID) {
        lock.withLock { state in
            guard var context = state.contexts[key], context.videoStartup.finish(claim) else { return }
            state.contexts[key] = context
        }
    }

    /// A post-start decoder recovery failed after this renderer had previously
    /// published readiness. Keep its held last frame in the layer tree, but revoke
    /// readiness for every slot that references it so liveness cannot claim playback
    /// and the next acquire is allowed to install a fresh renderer.
    func markRendererUnready(_ renderer: VideoRenderer) {
        let changed = lock.withLock { state -> Bool in
            let affectedKeys = state.contexts.compactMap { key, context in
                context.renderer === renderer ? key : nil
            }
            for key in affectedKeys {
                guard var context = state.contexts[key] else { continue }
                context.contentIsReady = false
                context.videoStartup.invalidate()
                state.contexts[key] = context
            }
            return !affectedKeys.isEmpty
        }
        if changed {
            extensionLog("  [Renderer #\(renderer.debugID)] revoked hosted readiness after terminal recovery failure")
            publishHostLiveness()
        }
    }

    /// Commit the first decoded frame only if the original slot still owns the
    /// claim. Never synchronously stop a renderer from its own decode callback.
    func setRenderer(_ renderer: VideoRenderer, videoID: String?, for key: DisplayKey, claim: UUID) -> Bool {
        let mediaFilename = videoID.flatMap { VideoLibrary.shared.entry(for: $0)?.filename }
        let previous = lock.withLock { state -> (VideoRenderer?, RemoteSceneRenderer?)? in
            guard var context = state.contexts[key], context.videoStartup.finish(claim) else { return nil }
            let previous = (context.renderer, context.remoteSceneRenderer)
            context.renderer = renderer
            context.remoteSceneRenderer = nil
            context.remoteSceneSession = nil
            context.videoID = videoID
            context.mediaFilename = mediaFilename
            context.contentIsReady = true
            state.contexts[key] = context
            return previous
        }
        guard let previous else {
            Lifecycle.queue.async { renderer.stop() }
            return false
        }
        Lifecycle.queue.async { [self] in
            previous.0?.stop()
            previous.1?.stop()
            guard context(for: key)?.renderer === renderer else { return }
            refreshMediaFraming(for: key)
            let policy = KeiraWallpaperExtension.currentPlaybackPolicy(forDisplayID: key.displayID)
            renderer.applyPolicy(policy)
            extensionLog("  [startup-policy #\(renderer.debugID)] display=\(key.displayID) policy=\(policy)")
        }
        publishHostLiveness()
        resumePendingPresentationRecovery(for: key)
        return true
    }

    /// Install a live Scene presenter into an existing surface slot, stopping
    /// whichever video or Scene presenter previously owned that slot.
    func setRemoteSceneRenderer(
        _ renderer: RemoteSceneRenderer?,
        videoID: String?,
        session: RemoteSceneSession?,
        for key: DisplayKey
    ) -> VideoRenderer? {
        let mediaFilename = videoID.flatMap {
            VideoLibrary.shared.entry(for: $0)?.filename
        }
        let previous = lock.withLock { state -> (VideoRenderer?, RemoteSceneRenderer?) in
            guard var context = state.contexts[key] else { return (nil, nil) }
            let previous = (context.renderer, context.remoteSceneRenderer)
            context.renderer = nil
            context.remoteSceneRenderer = renderer
            context.remoteSceneSession = renderer == nil ? nil : session
            context.videoID = videoID
            context.mediaFilename = mediaFilename
            context.videoStartup.invalidate()
            // A nil renderer is the successful static-image case. Callers invoke
            // this method only after either the image or remote surface is installed.
            context.contentIsReady = true
            state.contexts[key] = context
            return previous
        }
        previous.1?.stop(retainingLastFrame: renderer != nil)
        if renderer == nil { refreshMediaFraming(for: key) }
        publishHostLiveness()
        resumePendingPresentationRecovery(for: key)
        return previous.0
    }

    /// Mark a non-renderer surface (diagnostic still/gradient) ready only after its
    /// content has been installed and flushed to the remote context.
    func markContentReady(videoID: String?, for key: DisplayKey) {
        let mediaFilename = videoID.flatMap {
            VideoLibrary.shared.entry(for: $0)?.filename
        }
        lock.withLock { state in
            guard var context = state.contexts[key] else { return }
            context.videoID = videoID
            context.mediaFilename = mediaFilename
            context.videoStartup.invalidate()
            context.contentIsReady = true
            state.contexts[key] = context
        }
        publishHostLiveness()
        resumePendingPresentationRecovery(for: key)
    }

    /// Updates an already-presented Scene surface without replacing its renderer.
    /// Returns false when this slot does not currently host the requested Scene.
    func updateRemoteScenePresentation(
        _ entry: VideoEntry,
        session: RemoteSceneSession,
        for key: DisplayKey
    ) -> Bool {
        let renderer = lock.withLock { state -> RemoteSceneRenderer? in
            guard let context = state.contexts[key],
                  context.videoID == entry.id,
                  context.contentIsReady,
                  context.remoteSceneSession?.matchesPublishedSurface(session) == true
            else { return nil }
            return context.remoteSceneRenderer
        }
        guard let renderer else { return false }
        renderer.updatePresentation(entry, scaling: entry.scaling)
        lock.withLock { state in
            guard var context = state.contexts[key],
                  context.videoID == entry.id,
                  context.remoteSceneRenderer === renderer else { return }
            context.mediaFilename = entry.filename
            state.contexts[key] = context
        }
        publishHostLiveness()
        return true
    }

    /// Update the videoID a slot is tracking after an in-place `switchVideo`
    /// Reject a delayed video switch after a Scene has taken over this slot.
    @discardableResult
    func updateVideoID(_ videoID: String?, for key: DisplayKey, renderer: VideoRenderer? = nil) -> Bool {
        let mediaFilename = videoID.flatMap { VideoLibrary.shared.entry(for: $0)?.filename }
        let updated = lock.withLock { state in
            guard var context = state.contexts[key],
                  renderer == nil || context.renderer === renderer else { return false }
            context.videoID = videoID
            context.mediaFilename = mediaFilename
            state.contexts[key] = context
            return true
        }
        guard updated else { return false }
        Lifecycle.queue.async { [self] in refreshMediaFraming(for: key) }
        publishHostLiveness()
        return true
    }

    private func refreshMediaFraming(for key: DisplayKey) {
        guard let context = context(for: key), context.remoteSceneRenderer == nil,
              let id = context.videoID, let entry = VideoLibrary.shared.entry(for: id) else { return }
        RemoteSceneRenderer.updateMediaFraming(entry, in: context.rootLayer)
    }

    /// Snapshot every hosted surface so a Keira selection can update all of them
    /// without invalidating their CAContexts or restarting WallpaperAgent.
    func activeContexts() -> [(DisplayKey, ActiveWallpaper)] {
        lock.withLock { Array($0.contexts) }
    }

    /// Connection-independent presentation history belongs to the hosted surface.
    func updatePresentation(for key: DisplayKey, mode: String?, activity: String?) {
        dispatchPrecondition(condition: .onQueue(Lifecycle.queue))
        guard let context = context(for: key), !context.isPreview,
              context.isHostActive || !context.contentIsReady,
              let presentation = context.presentation else { return }
        if presentation.recovery.transition(mode: mode, activity: activity) {
            requestPresentationRecovery(for: key, reason: "presentation-\(mode ?? "unchanged")/\(activity ?? "unchanged")")
        }
    }

    /// Queue a readiness/acquire event with the identity of the original surface.
    /// Teardown and recreation of the same WallpaperID cannot resurrect old work.
    private func enqueuePresentationRecovery(for key: DisplayKey, reason: String) {
        guard let presentation = context(for: key)?.presentation else { return }
        Lifecycle.queue.async {
            guard self.context(for: key)?.presentation === presentation else { return }
            self.requestPresentationRecovery(for: key, reason: reason)
        }
    }

    private func resumePendingPresentationRecovery(for key: DisplayKey) {
        guard let presentation = context(for: key)?.presentation else { return }
        Lifecycle.queue.async {
            guard self.context(for: key)?.presentation === presentation,
                  let reason = presentation.recovery.pendingReason else { return }
            self.requestPresentationRecovery(for: key, reason: reason)
        }
    }

    /// One immediate refresh and one cancellable follow-up per event burst.
    /// Requests received during decode/startup stay pending until readiness.
    func requestPresentationRecovery(for key: DisplayKey, reason: String) {
        dispatchPrecondition(condition: .onQueue(Lifecycle.queue))
        guard let context = context(for: key), !context.isPreview,
              context.isHostActive || !context.contentIsReady,
              let presentation = context.presentation else { return }
        let revision = presentation.recovery.request(reason: reason)
        presentation.followUp?.cancel()
        let ready = context.isHostActive && context.contentIsReady
        if let reason = presentation.recovery.takeImmediate(
            ready: ready, now: ProcessInfo.processInfo.systemUptime
        ) {
            refreshPresentation(context, key: key, reason: reason)
        }
        let followUp = DispatchWorkItem { [weak self, weak presentation] in
            guard let self, let presentation,
                  let context = self.context(for: key), context.presentation === presentation,
                  let reason = presentation.recovery.takeSettled(
                      revision: revision, ready: context.isHostActive && context.contentIsReady,
                      now: ProcessInfo.processInfo.systemUptime
                  ) else { return }
            presentation.followUp = nil
            self.refreshPresentation(context, key: key, reason: reason)
        }
        presentation.followUp = followUp
        Lifecycle.queue.asyncAfter(deadline: .now() + WallpaperPresentationRecovery.settleDelay, execute: followUp)
    }

    private func refreshPresentation(_ context: ActiveWallpaper, key: DisplayKey, reason: String) {
        dispatchPrecondition(condition: .onQueue(Lifecycle.queue))
        guard let remote = context.caContext as? CAContext,
              let presentation = context.presentation else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        remote.layer = presentation.refresh()
        refreshMediaFraming(for: key)
        // Reparenting can invalidate AVFoundation's internal video placement.
        // Repair after the new tree belongs to its remote context, not while
        // the stable content root is temporarily detached during refresh().
        WallpaperSurfaceGeometry.layoutContent(context.rootLayer)
        CATransaction.commit()
        CATransaction.flush()
        extensionLog("  [presentation-recovery] \(reason) surface=\(key.surfaceUUID) context=\(context.contextId) bounds=\(context.rootLayer.bounds) scale=\(context.rootLayer.contentsScale) transportBounds=\(presentation.hostingRoot.bounds) transportPosition=\(presentation.hostingRoot.position) transportAnchor=\(presentation.hostingRoot.anchorPoint)")
    }

    /// Reconcile only owned live surfaces. Explicit XPC destinations subsequently
    /// supersede this fallback; the settled refresh uses the latest stored geometry.
    func displayConfigurationChanged(displayID: UInt32? = nil, reason: String) {
        dispatchPrecondition(condition: .onQueue(Lifecycle.queue))
        for (key, context) in activeContexts() {
            guard (context.isHostActive || !context.contentIsReady), !context.isPreview, context.presentation != nil,
                  displayID == nil || displayID == context.displayID else { continue }
            if let display = context.displayID,
               let geometry = WallpaperSurfaceGeometry.displayGeometry(for: display) {
                WallpaperSurfaceGeometry.reconcile(
                    context.rootLayer, request: nil, isPreview: false,
                    displaySize: geometry.size, displayScale: geometry.scale
                )
                if let scene = context.remoteSceneRenderer,
                   let entryID = context.videoID,
                   let entry = VideoLibrary.shared.entry(for: entryID) {
                    scene.updatePresentation(entry, scaling: entry.scaling)
                } else {
                    refreshMediaFraming(for: key)
                }
            }
            requestPresentationRecovery(for: key, reason: reason)
        }
    }

    /// Execute a closure for each active renderer (snapshot copy under lock, iteration outside).
    func forEachRendererWithDisplay(_ body: (VideoRenderer, UInt32?) -> Void) {
        let renderers = lock.withLock { state in
            state.contexts.values.compactMap { context in
                context.renderer.map { ($0, context.displayID) }
            }
        }
        for (renderer, displayID) in renderers { body(renderer, displayID) }
    }

    /// Execute a closure for each active renderer (snapshot copy under lock, iteration outside).
    func forEachRenderer(_ body: (VideoRenderer) -> Void) {
        let renderers = lock.withLock { state in
            state.contexts.values.compactMap(\.renderer)
        }
        for renderer in renderers {
            body(renderer)
        }
    }

    /// Execute a closure for renderers on a specific display.
    func forRenderers(displayID: UInt32, _ body: (VideoRenderer) -> Void) {
        let renderers = lock.withLock { state in
            state.contexts.values
                .filter { $0.displayID == displayID }
                .compactMap(\.renderer)
        }
        for renderer in renderers {
            body(renderer)
        }
    }

    // MARK: - WallpaperID ↔ display bridge (for per-display invalidate/teardown)

    /// Learned at acquire: this WallpaperID UUID maps to this surface `key`, so a later
    /// `invalidate(UUID)` can resolve which surface context to tear down.
    func registerWallpaperID(_ uuid: UUID, key: DisplayKey) {
        lock.withLock { $0.keyForWallpaperUUID[uuid] = key }
    }

    /// The surface key an invalidate's WallpaperID targets, if we know it.
    func resolveWallpaperKey(_ uuid: UUID) -> DisplayKey? {
        lock.withLock { $0.keyForWallpaperUUID[uuid] }
    }

    /// Resolve a snapshot request to the exact acquired surface. The fallback is
    /// only for older framework calls whose opaque ID contains no UUID; prefer a
    /// live surface over a Settings preview in that compatibility case.
    func snapshotTarget(for wallpaperUUID: UUID?) -> WallpaperSnapshotTarget? {
        lock.withLock { state in
            let exactContext = wallpaperUUID
                .flatMap { state.keyForWallpaperUUID[$0] }
                .flatMap { state.contexts[$0] }
            guard let context = exactContext
                ?? state.contexts.values.first(where: { !$0.isPreview })
                ?? state.contexts.values.first
            else { return nil }

            let scale = max(context.rootLayer.contentsScale, 1)
            return WallpaperSnapshotTarget(
                videoID: context.videoID,
                pixelWidth: max(Int((context.rootLayer.bounds.width * scale).rounded()), 1),
                pixelHeight: max(Int((context.rootLayer.bounds.height * scale).rounded()), 1)
            )
        }
    }

    /// Drop a WallpaperID mapping once its instance is invalidated.
    func forgetWallpaperID(_ uuid: UUID) {
        lock.withLock { _ = $0.keyForWallpaperUUID.removeValue(forKey: uuid) }
        // The retained CAContext remains during the re-acquire grace period, but
        // publishing now makes the invalidation transition observable.
        publishHostLiveness()
    }

    /// Per-surface teardown (the invalidate grace timer fired with no re-acquire — the Space
    /// closed, the preview dismissed, or the display slept): stop ONLY this surface's renderer
    /// and `-[CAContext invalidate]` its context, leaving other surfaces playing. Returns
    /// whether it tore down.
    @discardableResult
    func tearDownContext(for key: DisplayKey, ifPending claim: UUID? = nil) -> Bool {
        let removed = lock.withLock { state -> ActiveWallpaper? in
            if let claim, state.contexts[key]?.videoStartup.pending != claim { return nil }
            return state.contexts.removeValue(forKey: key)
        }
        guard let removed else { return false }
        removed.renderer?.stop()
        removed.remoteSceneRenderer?.stop()
        if let caContext = removed.caContext {
            invalidateRemoteContext(caContext)
        }
        publishHostLiveness()
        return true
    }

    /// Snapshot the extension's app-readable host contract. File IO happens
    /// outside the state lock; the revision prevents older concurrent writes
    /// from replacing a newer snapshot.
    func publishHostLiveness() {
        let snapshot = lock.withLock { state -> NativeHostLivenessSnapshot in
            state.livenessRevision &+= 1
            let readyContexts = state.contexts.values.filter {
                $0.contentIsReady && $0.isHostActive
            }
            let activeEntryIDs = Array(Set(readyContexts.compactMap(\.videoID))).sorted()
            let activeNonPreviewEntryIDs = Array(Set(readyContexts.compactMap { context in
                context.isPreview ? nil : context.videoID
            })).sorted()
            let hostedMedia = readyContexts.compactMap { context -> HostedMediaAcknowledgement? in
                guard let entryID = context.videoID,
                      let filename = context.mediaFilename else { return nil }
                return HostedMediaAcknowledgement(
                    entryID: entryID,
                    filename: filename,
                    isPreview: context.isPreview
                )
            }.sorted {
                if $0.entryID != $1.entryID { return $0.entryID < $1.entryID }
                if $0.isPreview != $1.isPreview { return !$0.isPreview }
                return $0.filename < $1.filename
            }
            let hostedScenes = Array(Set(state.contexts.values.compactMap { context -> HostedSceneAcknowledgement? in
                guard context.contentIsReady,
                      context.isHostActive,
                      context.remoteSceneRenderer?.hasCompletedFrame == true,
                      let entryID = context.videoID,
                      let session = context.remoteSceneSession,
                      let surfaceID = session.surfaceID,
                      surfaceID != 0
                else { return nil }
                return HostedSceneAcknowledgement(
                    entryID: entryID,
                    sessionToken: session.sessionToken,
                    providerPID: session.providerPID,
                    surfaceID: surfaceID,
                    isPreview: context.isPreview
                )
            })).sorted {
                if $0.entryID != $1.entryID { return $0.entryID < $1.entryID }
                if $0.isPreview != $1.isPreview { return !$0.isPreview }
                if $0.providerPID != $1.providerPID { return $0.providerPID < $1.providerPID }
                if $0.surfaceID != $1.surfaceID { return $0.surfaceID < $1.surfaceID }
                return $0.sessionToken < $1.sessionToken
            }
            return NativeHostLivenessSnapshot(
                revision: state.livenessRevision,
                activeContextCount: readyContexts.count,
                activeDesktopContextCount: readyContexts.lazy.count(where: { !$0.isPreview }),
                activeEntryIDs: activeEntryIDs,
                activeNonPreviewEntryIDs: activeNonPreviewEntryIDs,
                hostedMedia: hostedMedia,
                hostedScenes: hostedScenes
            )
        }
        NativeHostLivenessReceipt.publish(snapshot)
    }

    /// All unique display IDs from active contexts.
    func uniqueDisplayIDs() -> Set<UInt32> {
        lock.withLock { state in
            Set(state.contexts.values.compactMap(\.displayID))
        }
    }

    /// Get active context info for each unique display.
    func activeDisplayContexts() -> [(displayID: UInt32, videoID: String?)] {
        lock.withLock { state in
            var seen = Set<UInt32>()
            var result: [(displayID: UInt32, videoID: String?)] = []
            for context in state.contexts.values {
                guard let did = context.displayID, seen.insert(did).inserted else { continue }
                result.append((displayID: did, videoID: context.videoID))
            }
            return result
        }
    }

    var activeContextCount: Int {
        lock.withLock { $0.contexts.count }
    }

    /// Count of display slots with a running renderer.
    var liveContextCount: Int {
        lock.withLock { state in
            state.contexts.values.lazy.count(where: { $0.renderer != nil })
        }
    }

    /// Whether this display already has a live renderer for the same surface *role*
    /// (preview vs. live desktop) — i.e. an existing Keira surface WallpaperAgent
    /// is already hosting in the SAME CALayerHost this new acquire targets. Only such a
    /// same-role renderer is something the agent can keep compositing while the new
    /// context comes up: a live-desktop CALayerHost isn't held by a preview renderer, and
    /// vice versa. The acquire path uses this to decide reply timing: on a cold start
    /// (nothing to hold for THIS role) it replies as soon as the poster still is up; on
    /// a real same-role switch it defers the reply until the new context is rendering
    /// video, so the host swap lands directly on video with no still-flash.
    ///
    /// Splitting by role fixes the preview-first / desktop-second boot ordering: without
    /// this filter, the preview renderer would trip `hasLiveRenderer` for the incoming
    /// desktop acquire, the desktop reply would defer with nothing held in the desktop
    /// CALayerHost, and the desktop would show black until we finally replied.
    func hasLiveRenderer(onDisplay displayID: UInt32, isPreview: Bool) -> Bool {
        lock.withLock { state in
            state.contexts.values.contains { $0.displayID == displayID && $0.renderer != nil && $0.isPreview == isPreview }
        }
    }

    // MARK: - Properties

    var cacheDirectoryURL: URL? {
        get { lock.withLock { $0.cacheDirectoryURL } }
        set { lock.withLock { $0.cacheDirectoryURL = newValue } }
    }

    /// Currently selected video ID, persisted to UserDefaults.
    var currentVideoID: String? {
        get { lock.withLock { $0.currentVideoID } }
        set {
            lock.withLock { $0.currentVideoID = newValue }
            UserDefaults.standard.set(newValue, forKey: WallpaperState.selectedVideoKey)
        }
    }

    // MARK: - Display & Presentation State

    /// Snapshot the request/notification state atomically for policy evaluation.
    var playbackContext: WallpaperPlaybackContext {
        lock.withLock { $0.playbackContext }
    }

    func applyPresentationRequest(_ request: WallpaperPresentationRequest, previousMode: String, isPreview: Bool) {
        lock.withLock {
            $0.playbackContext.apply(request, previousMode: previousMode, isPreview: isPreview)
        }
    }

    /// Last known presentation mode from framework creation or update requests.
    var presentationMode: String {
        get { lock.withLock { $0.playbackContext.mode } }
        set { lock.withLock { $0.playbackContext.mode = newValue } }
    }

    /// Last known activity state from the framework's `update()` call.
    var activityState: String {
        get { lock.withLock { $0.playbackContext.activity } }
        set { lock.withLock { $0.playbackContext.activity = newValue } }
    }

    /// Whether all displays are currently asleep.
    var isDisplayAsleep: Bool {
        get { lock.withLock { $0.playbackContext.isDisplayAsleep } }
        set { lock.withLock { $0.playbackContext.isDisplayAsleep = newValue } }
    }

    /// Whether the screen is currently locked (lock screen showing).
    /// Tracked via `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked`
    /// distributed notifications.
    var isScreenLocked: Bool {
        get { lock.withLock { $0.playbackContext.isScreenLocked } }
        set { lock.withLock { $0.playbackContext.isScreenLocked = newValue } }
    }
}

/// Force the WindowServer to reclaim a remote `CAContext`. Dropping our Swift
/// reference (ARC) is NOT enough: the context is refcounted across processes, and
/// WallpaperAgent's `CALayerHost` keeps the context's layer tree resident in the
/// render server until it's explicitly invalidated. Without this, every wallpaper
/// switch leaves a pinned tree behind → escalating composite cost / gray, reset
/// only by `killall WallpaperAgent`. `-[CAContext invalidate]` reclaims it even
/// while a consumer host is still attached.
func invalidateRemoteContext(_ caContext: AnyObject) {
    let sel = NSSelectorFromString("invalidate")
    guard let object = caContext as? NSObject, object.responds(to: sel) else { return }
    object.perform(sel)
}
