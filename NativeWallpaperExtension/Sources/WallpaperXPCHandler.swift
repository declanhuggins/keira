import AppKit
import AVFoundation
import CoreMedia
import os
import QuartzCore

/// Builds the adaptive variant selector for a renderer. Captures only Sendable
/// values (the choice ID + a fallback URL), so it can cross into the render Task.
/// Reading the per-context `choice` (not the process-wide `currentVideoID`) keeps
/// each display on its own selection — otherwise every renderer would converge on
/// whichever choice was set most recently (multi-monitor bug).
func makeVariantSelector(choice: String?, fallback: URL) -> @Sendable () -> URL {
    {
        guard let videoID = choice else { return fallback }
        let state = WallpaperState.shared
        let prefs = WallpaperPrefs.shared
        let policy = PlaybackPolicy.compute(
            presentationMode: state.presentationMode,
            activityState: state.activityState,
            isScreenLocked: state.isScreenLocked,
            isDisplayAsleep: state.isDisplayAsleep,
            userPaused: prefs.userPaused,
            alwaysPauseDesktop: prefs.alwaysPauseDesktop,
            alwaysPauseLockScreen: prefs.alwaysPauseLockScreen,
            pauseWhenOccluded: prefs.pauseWhenOccluded,
            desktopOccluded: prefs.desktopOccluded,
            powerState: PowerMonitor.shared.currentState,
        )
        return VideoLibrary.shared.bestVariantURL(for: videoID, policy: policy) ?? fallback
    }
}

/// Process-wide serialization for wallpaper lifecycle XPC. Every connection gets its
/// own `WallpaperXPCHandler`, but the Agent multiplexes desktop + Settings-preview +
/// thumbnail connections, so lifecycle callbacks (acquire/update/invalidate/choice
/// change) can otherwise interleave across connections. We funnel them all through ONE
/// serial queue — mirroring Apple's single `Controller`-actor `AsyncQueue` — so an
/// invalidate can't slip between the halves of an acquire.
/// Carries a non-Sendable value (e.g. a `CALayer`) into a `Task` without tainting the
/// closure's isolation region. `nonisolated(unsafe)` on a local isn't enough under Swift 6.2
/// region-based isolation — capturing the raw layer merges other (Sendable) captures like
/// `videoURL` into a non-Sendable region, which then trips the `sending` checker across the
/// sibling BMP-snapshot Task. Boxing makes the capture genuinely Sendable.
struct SendableBox<T>: @unchecked Sendable { let value: T }

private func rendererAcquireError(
    code: Int,
    description: String,
    underlyingError: (any Error)? = nil
) -> NSError {
    var userInfo: [String: Any] = [NSLocalizedDescriptionKey: description]
    if let underlyingError {
        userInfo[NSUnderlyingErrorKey] = underlyingError as NSError
    }
    return NSError(domain: "KeiraWallpaperExtension.Renderer", code: code, userInfo: userInfo)
}

enum Lifecycle {
    static let queue = DispatchQueue(label: "com.keiraengine.keira.wallpaper-extension.lifecycle")

    /// Pending per-display teardown timers. Touched ONLY on `queue`.
    nonisolated(unsafe) static var teardownTimers: [DisplayKey: DispatchWorkItem] = [:]

    /// Grace between an invalidate of a display's LIVE wallpaper and actually tearing it
    /// down. A re-acquire (display woke / switched) cancels it; only a display that stays
    /// gone (asleep/removed) lets it fire. Short enough to save power promptly, long enough
    /// to ride out a brief sleep/wake flicker.
    static let teardownGrace: TimeInterval = 15.0
}

/// Arm (or re-arm) the teardown timer for a display whose live wallpaper was invalidated.
/// MUST be called on `Lifecycle.queue`.
private func scheduleTeardown(for key: DisplayKey) {
    Lifecycle.teardownTimers[key]?.cancel()
    let item = DispatchWorkItem {
        Lifecycle.teardownTimers[key] = nil
        let torn = WallpaperState.shared.tearDownContext(for: key)
        extensionLog("  [teardown] grace fired for display \(key.displayID) → \(torn ? "stopped renderer + invalidated CAContext" : "nothing to tear down")")
    }
    Lifecycle.teardownTimers[key] = item
    Lifecycle.queue.asyncAfter(deadline: .now() + Lifecycle.teardownGrace, execute: item)
}

/// Cancel a display's pending teardown because it was re-acquired (woke / switched).
/// MUST be called on `Lifecycle.queue`.
private func cancelTeardown(for key: DisplayKey) {
    if let item = Lifecycle.teardownTimers.removeValue(forKey: key) {
        item.cancel()
        extensionLog("  [teardown] cancelled pending teardown for display \(key.displayID) (re-acquired)")
    }
}

final class WallpaperXPCHandler: NSObject, WallpaperExtensionXPCProtocol {
    /// Proxy to call methods on WallpaperAgent (ping, invalidateSnapshots, etc.).
    /// Lock-backed: it's assigned in `accept(connection:)` and nilled from the
    /// invalidation queue, while XPC callbacks read it from the message queue.
    /// The proxy existential isn't Sendable, so this uses a plain `NSLock` around
    /// `nonisolated(unsafe)` storage rather than `OSAllocatedUnfairLock` (whose
    /// `withLock` body is `@Sendable` and would reject the non-Sendable value).
    private let agentProxyLock = NSLock()
    private nonisolated(unsafe) var _agentProxy: (any WallpaperExtensionProxyXPCProtocol)?
    var agentProxy: (any WallpaperExtensionProxyXPCProtocol)? {
        get { agentProxyLock.lock(); defer { agentProxyLock.unlock() }; return _agentProxy }
        set { agentProxyLock.lock(); defer { agentProxyLock.unlock() }; _agentProxy = newValue }
    }

    /// PID of the peer on this connection (WallpaperAgent vs. Settings preview vs.
    /// the thumbnail service), set in `accept(connection:)`. Logged so acquire and
    /// invalidation can be attributed to a specific connection.
    var connectionPID: Int32 = -1

    /// Whether this connection's most recent acquire was a Settings *preview*
    /// (`isPreview: true`). A preview connection reports its own presentation state
    /// (which idles/toggles as the picker is interacted with), and since every
    /// connection shares the one desktop renderer, letting a preview's `update()`
    /// apply pause policy would freeze the visible desktop wallpaper. Preview
    /// connections therefore don't drive playback; only the live desktop connection
    /// (`isPreview: false`) does.
    private var acquiredAsPreview = false

    /// Whether any exported method has been invoked on this connection. Read by the
    /// invalidationHandler: a connection that is accepted and invalidated without ever
    /// serving a method is "empty" — the WallpaperAgent spiral-of-death signal
    /// (see SpiralRecovery). Set synchronously at each method's entry, before any queue hop.
    private let servedMethod = OSAllocatedUnfairLock(initialState: false)
    var didServeMethod: Bool {
        servedMethod.withLock { $0 }
    }

    /// Mark this connection as healthy (a real method arrived) and clear any spiral run.
    /// Call first thing in every exported entry point.
    private func markServed() {
        servedMethod.withLock { $0 = true }
        SpiralRecovery.noteHealthyConnection()
    }

    // MARK: - Lifecycle

    /// Stable per-display surface UUID for the rare acquire that carries no WallpaperID — so
    /// such acquires still collapse to one context per display (old behavior) instead of
    /// minting a fresh context each time. Encodes the displayID into a fixed UUID layout.
    static func fallbackSurfaceUUID(forDisplay displayID: UInt32) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012x", displayID))
            ?? UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    }

    func acquire(withId id: Any?, request: Any?, reply: @escaping @Sendable (Any?, (any Error)?) -> Void) {
        markServed()
        nonisolated(unsafe) let unsafeRequest = request
        nonisolated(unsafe) let unsafeID = id
        nonisolated(unsafe) let handler = self
        Lifecycle.queue.async { handler.acquireBody(id: unsafeID, request: unsafeRequest, reply: reply) }
    }

    private func acquireBody(id: Any?, request: Any?, reply: @escaping @Sendable (Any?, (any Error)?) -> Void) {
        traceLog("=== ACQUIRE ===")

        // Extract destination size from WallpaperCreationRequestXPC
        var destSize = CGSize(width: 2_560, height: 1_440) // fallback
        var scaleFactor: CGFloat = 2.0
        var isPreview = false
        var displayID: UInt32?
        if let reqObj = request as? NSObject {
            let mirror = Mirror(reflecting: reqObj)
            for child in mirror.children {
                let reqMirror = Mirror(reflecting: child.value)
                for prop in reqMirror.children {
                    if prop.label == "destination" {
                        let destMirror = Mirror(reflecting: prop.value)
                        for destProp in destMirror.children {
                            if destProp.label == "size", let size = destProp.value as? CGSize {
                                destSize = size
                            } else if destProp.label == "scaleFactor", let sf = destProp.value as? CGFloat {
                                scaleFactor = sf
                            } else if destProp.label == "directDisplayID", let did = destProp.value as? UInt32 {
                                displayID = did
                            }
                        }
                    } else if prop.label == "isPreview", let preview = prop.value as? Bool {
                        isPreview = preview
                    } else if prop.label == "cacheDirectory" {
                        if let url = prop.value as? URL {
                            WallpaperState.shared.cacheDirectoryURL = url
                        }
                    }
                }
            }
        }
        let requestedChoice = WallpaperChoiceRequest(request)
        let choiceConfiguration = VideoLibrary.shared.preferredChoice(fallback: requestedChoice.entryID)
        traceLog("  destination: \(destSize) @\(scaleFactor)x, isPreview: \(isPreview), pid: \(connectionPID), choice: \(choiceConfiguration ?? "nil")")
        acquiredAsPreview = isPreview

        // A fresh process may start after loginwindow's lock notification. The
        // creation request already carries the state; do not wait for UPDATE.
        let initialPresentation = WallpaperPresentationRequest(request)
        WallpaperState.shared.applyPresentationRequest(
            initialPresentation, previousMode: previousPresentationMode, isPreview: isPreview
        )
        if !isPreview {
            if let mode = initialPresentation.mode { previousPresentationMode = mode }
            KeiraWallpaperExtension.recomputeAndApplyPolicy()
            extensionLog("  [startup-presentation] mode=\(initialPresentation.mode ?? "unchanged") activity=\(initialPresentation.activity ?? "unchanged")")
        }

        // Each acquire's `choiceConfiguration` is authoritative for *this* display's
        // context. Do NOT mutate the process-wide `currentVideoID` here based on a
        // diff — concurrent acquires for different displays would race and a renderer
        // can end up initialized with the wrong monitor's video. The global tracks
        // the last user-picked choice (via `selectedChoicesDidChange`); we only seed
        // it on first launch when UserDefaults has no value yet, so the menu-bar UI
        // has something sensible to show before the user picks anything.
        if WallpaperState.shared.currentVideoID == nil, let videoID = choiceConfiguration {
            WallpaperState.shared.currentVideoID = videoID
        }

        // Each WallpaperID (a Space, the lock-screen surface, or a Settings preview) is its own
        // hosted surface and must get its OWN CAContext — sharing one context per display let a
        // second Space or the lock surface steal it and black out the first. Key the context by
        // the WallpaperID UUID; fall back to a per-display constant if an id ever lacks one.
        let displayID0 = displayID ?? 0
        let surfaceUUID = extractWallpaperUUID(fromID: id) ?? Self.fallbackSurfaceUUID(forDisplay: displayID0)
        let key = DisplayKey(displayID: displayID0, surfaceUUID: surfaceUUID)
        WallpaperState.shared.registerWallpaperID(surfaceUUID, key: key)
        // A re-acquire of THIS surface (display woke / preview refresh / switch) cancels its
        // pending teardown so a brief invalidate→re-acquire flicker doesn't drop it.
        cancelTeardown(for: key)
        let videoURL = VideoLibrary.shared.videoURL(forChoice: choiceConfiguration)
        let publishedFallbackStill = choiceConfiguration
            .flatMap { VideoLibrary.shared.entry(for: $0) }
            .flatMap { VideoLibrary.shared.fullQualityFallbackImage(for: $0) }
        let cachedStill = loadCachedSnapshotImage(forChoice: choiceConfiguration)
            ?? publishedFallbackStill

        // Keira picture entries and Scene entries cross the private integration
        // boundary here. Pictures are placed in an IOSurface-backed sample layer.
        // Each Space, display and Lock Screen hosts its own presenter for
        // the Scene provider’s shared IOSurface.
        if let entryID = choiceConfiguration,
           let entry = VideoLibrary.shared.entry(for: entryID) {
            if let session = RemoteSceneBridge.session(for: entryID, displayID: displayID) {
                if let surface = RemoteSceneBridge.surface(for: session) {
                    extensionLog("  [acquire] Mirroring live Scene IOSurface \(session.surfaceID ?? 0) for \(entryID)")
                    acquireSpecialContent(
                        .remoteSurface(surface, entry, session),
                        key: key,
                        displayID: displayID,
                        destinationSize: destSize,
                        scaleFactor: scaleFactor,
                        choice: choiceConfiguration,
                        isPreview: isPreview,
                        reply: reply
                    )
                    return
                }
                extensionLog("  [acquire] Scene session has no shareable surface; using preview for \(entryID)")
            }
            if let image = RemoteSceneBridge.image(for: entry) {
                extensionLog("  [acquire] Live Scene unavailable; using \(entry.resolution.width)x\(entry.resolution.height) preview for \(entryID)")
                acquireSpecialContent(
                    .image(image, entry),
                    key: key,
                    displayID: displayID,
                    destinationSize: destSize,
                    scaleFactor: scaleFactor,
                    choice: choiceConfiguration,
                    isPreview: isPreview,
                    reply: reply
                )
                return
            }
        }

        // Diagnostic bisection: host a still only (no video pipeline). Same context
        // reuse/create/reply as below — that's what we're stress-testing — but no renderer.
        if Bisect.stillOnly {
            acquireStillOnlyBisect(key: key, displayID: displayID, destSize: destSize, scaleFactor: scaleFactor, videoURL: videoURL, cachedStill: cachedStill, choice: choiceConfiguration, reply: reply)
            return
        }

        // ---- REUSE: this surface's persistent context already exists ----
        // A retained context is returned only if it already has presentable content,
        // or after a newly-created renderer has enqueued its first real frame. A bare
        // context (including one whose renderer create is racing) is never advertised
        // to WallpaperAgent as a playing surface.
        if let existing = WallpaperState.shared.context(for: key) {
            WallpaperSurfaceGeometry.update(existing.rootLayer, size: destSize, scale: scaleFactor)
            traceLog("  [acquire] REUSE ctx=\(existing.contextId) display=\(key.displayID) storedVideoID=\(existing.videoID ?? "nil") newChoice=\(choiceConfiguration ?? "nil") renderer=\(existing.renderer.map { "#\($0.debugID)" } ?? "nil") videoURL=\(videoURL?.lastPathComponent ?? "nil")")
            guard let replyObj = createRemoteContextXPC(contextId: existing.contextId) else {
                reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 3, userInfo: nil)); return
            }

            if ColorDiag.enabled {
                colorDiagInstall(rootLayer: existing.rootLayer, for: key)
                WallpaperState.shared.markContentReady(videoID: choiceConfiguration, for: key)
                WallpaperState.shared.recordContextReuse(for: key)
                reply(replyObj, nil)
                return
            }

            if existing.videoID == choiceConfiguration,
               existing.renderer != nil,
               existing.contentIsReady {
                if let id = choiceConfiguration, let entry = VideoLibrary.shared.entry(for: id) {
                    RemoteSceneRenderer.updateMediaFraming(entry, in: existing.rootLayer)
                }
                traceLog("  [acquire] SAME choice (\(choiceConfiguration ?? "nil")) + verified renderer present → no swap")
                WallpaperState.shared.recordContextReuse(for: key)
                reply(replyObj, nil)
                return
            }
            guard let videoURL else {
                extensionLog("  [acquire] no playable video for \(choiceConfiguration ?? "unknown") — failing instead of returning stale content")
                reply(nil, rendererAcquireError(
                    code: 10,
                    description: "No playable video file is available for \(choiceConfiguration ?? "the requested wallpaper")"
                ))
                return
            }
            extensionLog("  [acquire] switching to \(videoURL.lastPathComponent) (renderer \(existing.renderer != nil ? "present → switchVideo" : "nil → create"))")
            let selector = makeVariantSelector(choice: choiceConfiguration, fallback: videoURL)
            if let renderer = existing.renderer, existing.contentIsReady {
                // Switch the video IN PLACE on the already-hosted display layer.
                // Building a fresh renderer here (new AVSampleBufferDisplayLayer) is
                // what broke switching — a layer added to an already-hosted context
                // doesn't composite. Reuse the existing layer instead.
                renderer.setVideoGravity(videoGravity(forChoice: choiceConfiguration))
                let boxedReply = SendableBox(value: replyObj)
                let requestedChoice = choiceConfiguration
                renderer.switchVideo(to: videoURL) { result in
                    switch result {
                    case .success:
                        guard WallpaperState.shared.updateVideoID(requestedChoice, for: key, renderer: renderer) else {
                            reply(nil, rendererAcquireError(
                                code: 11,
                                description: "The wallpaper surface was invalidated while its video was preparing"
                            ))
                            return
                        }
                        renderer.variantSelector = selector
                        WallpaperPrefs.shared.setActive(true)
                        WallpaperState.shared.recordContextReuse(for: key)
                        reply(boxedReply.value, nil)
                    case let .failure(failure):
                        extensionLog("  [Renderer] in-place switch failed: \(failure.localizedDescription)")
                        reply(nil, rendererAcquireError(
                            code: 8,
                            description: "Video playback did not produce a replacement frame for \(videoURL.lastPathComponent)",
                            underlyingError: failure
                        ))
                    }
                }
            } else if let claim = WallpaperState.shared.claimRendererCreate(for: key) {
                // Context exists but no renderer yet AND no create already in flight —
                // attach one to the existing root layer. The claim prevents a racing
                // (preview) acquire from creating a duplicate renderer on the same layer.
                let boxedRoot = SendableBox(value: existing.rootLayer)
                let boxedReply = SendableBox(value: replyObj)
                let gravity = videoGravity(forChoice: choiceConfiguration)
                Task { [boxedRoot, boxedReply, videoURL, cachedStill, selector, key, choiceConfiguration, gravity] in
                    let renderer: VideoRenderer
                    do {
                        renderer = try await VideoRenderer.create(rootLayer: boxedRoot.value, videoURL: videoURL, stillImage: cachedStill, videoGravity: gravity)
                    } catch {
                        extensionLog("  [Renderer] swap create failed: \(error)")
                        WallpaperState.shared.clearRendererPending(for: key, claim: claim)
                        reply(nil, rendererAcquireError(
                            code: 7,
                            description: "Could not create a video renderer for \(videoURL.lastPathComponent)",
                            underlyingError: error
                        ))
                        return
                    }
                    renderer.variantSelector = selector
                    renderer.start(initialPolicy: {
                        KeiraWallpaperExtension.currentPlaybackPolicy(forDisplayID: key.displayID)
                    }) { result in
                        switch result {
                        case .success:
                            guard WallpaperState.shared.setRenderer(renderer, videoID: choiceConfiguration, for: key, claim: claim) else {
                                reply(nil, rendererAcquireError(code: 11, description: "The wallpaper changed while the video was preparing"))
                                return
                            }
                            WallpaperPrefs.shared.setActive(true)
                            WallpaperState.shared.recordContextReuse(for: key)
                            reply(boxedReply.value, nil)
                        case let .failure(failure):
                            WallpaperState.shared.clearRendererPending(for: key, claim: claim)
                            extensionLog("  [Renderer] swap startup failed: \(failure.localizedDescription)")
                            reply(nil, rendererAcquireError(
                                code: 8,
                                description: "Video playback did not produce a first frame for \(videoURL.lastPathComponent)",
                                underlyingError: failure
                            ))
                        }
                    }
                }
            } else {
                extensionLog("  [acquire] renderer creation still pending for display \(key.displayID) — asking WallpaperAgent to reacquire")
                reply(nil, rendererAcquireError(
                    code: 9,
                    description: "The requested wallpaper surface is still preparing; reacquisition is required"
                ))
            }
            let w = Int(destSize.width * scaleFactor), h = Int(destSize.height * scaleFactor)
            Task { [videoURL, choiceConfiguration, w, h] in await writeBMPSnapshot(videoURL: videoURL, videoID: choiceConfiguration, displayPixelWidth: w, displayPixelHeight: h) }
            return
        }

        // ---- CREATE: first acquire for this display slot ----
        var contextOptions: [String: Any] = [:]
        if let did = displayID { contextOptions["displayId"] = did }
        let caContextRaw: Any? = contextOptions.isEmpty
            ? CAContext.remoteContext()
            : CAContext.perform(NSSelectorFromString("remoteContextWithOptions:"), with: contextOptions)?.takeUnretainedValue()
        guard let caContext = caContextRaw as? CAContext, caContext.contextId != 0 else {
            extensionLog("  ERROR: remote CAContext creation failed — failing acquire")
            reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to create remote CAContext"]))
            return
        }
        let contextId = caContext.contextId

        let layerFrame = CGRect(origin: .zero, size: destSize)
        let rootLayer = CALayer()
        WallpaperSurfaceGeometry.update(rootLayer, size: destSize, scale: scaleFactor)
        rootLayer.contentsGravity = .resizeAspectFill
        if let cachedStill { rootLayer.contents = cachedStill }
        // installContext publishes only the origin-anchored transport root.
        // Never commit the sized content root directly, even before acquisition.

        guard let replyObj = createRemoteContextXPC(contextId: contextId) else {
            reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 3, userInfo: nil)); return
        }

        // Install the persistent slot now (renderer added async) so a concurrent
        // acquire for the same display reuses this context instead of creating another.
        WallpaperState.shared.installContext(
            ActiveWallpaper(caContext: caContext, contextId: contextId, rootLayer: rootLayer, renderer: nil, displayID: displayID, videoID: choiceConfiguration, isPreview: isPreview),
            for: key,
        )
        extensionLog("  Created context \(contextId) for display \(key.displayID)")

        // NB: the XPC reply is DEFERRED until the new context is actually displaying
        // video (in the render Task below). WallpaperAgent hosts a context only after it
        // receives this reply, and keeps compositing the OLD wallpaper's context until
        // then. Replying immediately (as before) made the agent swap to a not-yet-
        // rendering context — the blink / still-flash / zoom on every switch. Gating the
        // reply on the first composited frame makes the host swap land directly on live
        // video, matching Apple's own extensions (which likewise don't reply until ready).
        // Every branch below still replies exactly once so the acquire can never hang.

        if ColorDiag.enabled {
            colorDiagInstall(rootLayer: rootLayer, for: key)
            WallpaperState.shared.markContentReady(videoID: choiceConfiguration, for: key)
            WallpaperState.shared.recordContextReuse(for: key)
            reply(replyObj, nil)
            return
        }

        guard let videoURL else {
            if let choiceConfiguration {
                extensionLog("  [acquire] explicit choice \(choiceConfiguration) has no playable file — failing acquire")
                WallpaperState.shared.tearDownContext(for: key)
                reply(nil, rendererAcquireError(
                    code: 10,
                    description: "No playable video file is available for \(choiceConfiguration)"
                ))
                return
            }
            // No video file — solid gradient fallback. Static content, so it's ready as
            // soon as it's installed; reply immediately. This is reachable only for a
            // genuinely choice-less bootstrap acquire.
            let gradientLayer = CAGradientLayer()
            gradientLayer.colors = [
                CGColor(red: 0.2, green: 0.0, blue: 0.5, alpha: 1.0),
                CGColor(red: 0.0, green: 0.3, blue: 0.7, alpha: 1.0),
                CGColor(red: 0.0, green: 0.6, blue: 0.4, alpha: 1.0),
            ]
            gradientLayer.startPoint = CGPoint(x: 0, y: 0)
            gradientLayer.endPoint = CGPoint(x: 1, y: 1)
            gradientLayer.frame = layerFrame
            gradientLayer.contentsScale = scaleFactor
            CATransaction.begin(); CATransaction.setDisableActions(true)
            rootLayer.addSublayer(gradientLayer)
            CATransaction.commit(); CATransaction.flush()
            WallpaperState.shared.markContentReady(videoID: choiceConfiguration, for: key)
            WallpaperState.shared.recordContextReuse(for: key)
            reply(replyObj, nil)
            extensionLog("  No video file found — solid color fallback")
            return
        }

        // Claim this surface's create slot. Even on a cold start, do not reply with
        // the seeded poster alone: the acquire represents a *video* wallpaper and is
        // successful only once AVFoundation has yielded and enqueued a real frame.
        if let claim = WallpaperState.shared.claimRendererCreate(for: key) {
            traceLog("  Setting up VideoRenderer with: \(videoURL.lastPathComponent)")
            let boxedRoot = SendableBox(value: rootLayer)
            // The reply object is non-Sendable; box it to cross into the render Task.
            let boxedReply = SendableBox(value: replyObj)
            let selector = makeVariantSelector(choice: choiceConfiguration, fallback: videoURL)
            let gravity = videoGravity(forChoice: choiceConfiguration)
            Task { [boxedRoot, boxedReply, videoURL, cachedStill, selector, key, choiceConfiguration, gravity] in
                let renderer: VideoRenderer
                do {
                    renderer = try await VideoRenderer.create(rootLayer: boxedRoot.value, videoURL: videoURL, stillImage: cachedStill, videoGravity: gravity)
                } catch {
                    extensionLog("  [Renderer] Failed to create: \(error)")
                    WallpaperState.shared.tearDownContext(for: key, ifPending: claim)
                    reply(nil, rendererAcquireError(
                        code: 7,
                        description: "Could not create a video renderer for \(videoURL.lastPathComponent)",
                        underlyingError: error
                    ))
                    return
                }
                renderer.variantSelector = selector
                renderer.start(initialPolicy: {
                    KeiraWallpaperExtension.currentPlaybackPolicy(forDisplayID: key.displayID)
                }) { result in
                    switch result {
                    case .success:
                        guard WallpaperState.shared.setRenderer(renderer, videoID: choiceConfiguration, for: key, claim: claim) else {
                            reply(nil, rendererAcquireError(code: 11, description: "The wallpaper changed while the video was preparing"))
                            return
                        }
                        WallpaperPrefs.shared.setActive(true)
                        WallpaperState.shared.recordContextReuse(for: key)
                        reply(boxedReply.value, nil)
                    case let .failure(failure):
                        extensionLog("  [Renderer] Startup failed: \(failure.localizedDescription)")
                        // The failed renderer has already stopped itself and removed its
                        // layers. Drop the unhosted context shell so liveness and a later
                        // acquire cannot mistake it for a usable surface.
                        WallpaperState.shared.tearDownContext(for: key, ifPending: claim)
                        reply(nil, rendererAcquireError(
                            code: 8,
                            description: "Video playback did not produce a first frame for \(videoURL.lastPathComponent)",
                            underlyingError: failure
                        ))
                    }
                }
            }
        } else {
            extensionLog("  [acquire] renderer create claim unexpectedly unavailable for new surface \(key.surfaceUUID)")
            WallpaperState.shared.tearDownContext(for: key)
            reply(nil, rendererAcquireError(
                code: 9,
                description: "The requested wallpaper surface could not begin preparing; reacquisition is required"
            ))
        }
        let w = Int(destSize.width * scaleFactor), h = Int(destSize.height * scaleFactor)
        Task { await writeBMPSnapshot(videoURL: videoURL, videoID: choiceConfiguration, displayPixelWidth: w, displayPixelHeight: h) }
    }

    private func videoGravity(forChoice choice: String?) -> AVLayerVideoGravity {
        let scaling = choice.flatMap { VideoLibrary.shared.entry(for: $0)?.scaling }
        return RemoteSceneBridge.videoGravity(for: scaling)
    }

    private enum SpecialContent {
        case image(CGImage, VideoEntry)
        case remoteSurface(IOSurface, VideoEntry, RemoteSceneSession)
    }

    private func acquireSpecialContent(
        _ content: SpecialContent,
        key: DisplayKey,
        displayID: UInt32?,
        destinationSize: CGSize,
        scaleFactor: CGFloat,
        choice: String?,
        isPreview: Bool,
        reply: @escaping @Sendable (Any?, (any Error)?) -> Void
    ) {
        if let existing = WallpaperState.shared.context(for: key) {
            WallpaperSurfaceGeometry.update(existing.rootLayer, size: destinationSize, scale: scaleFactor)
            guard let replyObject = createRemoteContextXPC(contextId: existing.contextId) else {
                reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 3)); return
            }
            let remoteSceneRenderer: RemoteSceneRenderer?
            let remoteSceneSession: RemoteSceneSession?
            switch content {
            case let .image(image, entry):
                guard RemoteSceneBridge.installImage(image, in: existing.rootLayer, presentation: entry) else {
                    reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 5)); return
                }
                remoteSceneRenderer = nil
                remoteSceneSession = nil
            case let .remoteSurface(surface, entry, session):
                guard let renderer = RemoteSceneBridge.installSurface(
                    surface,
                    in: existing.rootLayer,
                    scaling: entry.scaling,
                    displayID: displayID,
                    presentation: entry
                ) else {
                    reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 6)); return
                }
                remoteSceneRenderer = renderer
                remoteSceneSession = session
            }
            WallpaperState.shared.setRemoteSceneRenderer(
                remoteSceneRenderer,
                videoID: choice,
                session: remoteSceneSession,
                for: key
            )?.stop()
            WallpaperState.shared.recordContextReuse(for: key)
            WallpaperPrefs.shared.setActive(true)
            reply(replyObject, nil)
            return
        }

        var options: [String: Any] = [:]
        if let displayID { options["displayId"] = displayID }
        let rawContext: Any? = options.isEmpty
            ? CAContext.remoteContext()
            : CAContext.perform(NSSelectorFromString("remoteContextWithOptions:"), with: options)?.takeUnretainedValue()
        guard let context = rawContext as? CAContext, context.contextId != 0 else {
            reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 4)); return
        }

        let rootLayer = CALayer()
        WallpaperSurfaceGeometry.update(rootLayer, size: destinationSize, scale: scaleFactor)
        let remoteSceneRenderer: RemoteSceneRenderer?
        let remoteSceneSession: RemoteSceneSession?
        switch content {
        case let .image(image, entry):
            guard RemoteSceneBridge.installImage(image, in: rootLayer, presentation: entry) else {
                reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 5)); return
            }
            remoteSceneRenderer = nil
            remoteSceneSession = nil
        case let .remoteSurface(surface, entry, session):
            guard let renderer = RemoteSceneBridge.installSurface(
                surface,
                in: rootLayer,
                scaling: entry.scaling,
                displayID: displayID,
                presentation: entry
            ) else {
                reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 6)); return
            }
            remoteSceneRenderer = renderer
            remoteSceneSession = session
        }
        guard let replyObject = createRemoteContextXPC(contextId: context.contextId) else {
            reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 3)); return
        }
        WallpaperState.shared.installContext(
            ActiveWallpaper(
                caContext: context,
                contextId: context.contextId,
                rootLayer: rootLayer,
                renderer: nil,
                displayID: displayID,
                videoID: choice,
                isPreview: isPreview,
                contentIsReady: true,
                remoteSceneRenderer: remoteSceneRenderer,
                remoteSceneSession: remoteSceneSession
            ),
            for: key
        )
        WallpaperPrefs.shared.setActive(true)
        WallpaperState.shared.recordContextReuse(for: key)
        reply(replyObject, nil)
    }

    /// Bisection acquire: identical CAContext reuse/create/reply as `acquireBody`, but
    /// hosts a still (via `bisectShowStill`) instead of a VideoRenderer. Runs on
    /// `Lifecycle.queue`. See StillBisect.swift.
    private func acquireStillOnlyBisect(key: DisplayKey, displayID: UInt32?, destSize: CGSize, scaleFactor: CGFloat, videoURL: URL?, cachedStill: CGImage?, choice: String?, reply: @escaping @Sendable (Any?, (any Error)?) -> Void) {
        if let existing = WallpaperState.shared.context(for: key) {
            WallpaperSurfaceGeometry.update(existing.rootLayer, size: destSize, scale: scaleFactor)
            traceLog("  [bisect] REUSE ctx=\(existing.contextId) display=\(key.displayID) stored=\(existing.videoID ?? "nil") new=\(choice ?? "nil")")
            guard let replyObj = createRemoteContextXPC(contextId: existing.contextId) else {
                reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 3, userInfo: nil)); return
            }
            WallpaperState.shared.recordContextReuse(for: key)
            reply(replyObj, nil)
            if existing.videoID == choice {
                traceLog("  [bisect] SAME choice → no re-seed")
                return
            }
            bisectShowStill(videoURL: videoURL, cachedStill: cachedStill, rootLayer: existing.rootLayer, for: key)
            WallpaperState.shared.updateVideoID(choice, for: key)
            return
        }

        var contextOptions: [String: Any] = [:]
        if let did = displayID { contextOptions["displayId"] = did }
        let caContextRaw: Any? = contextOptions.isEmpty
            ? CAContext.remoteContext()
            : CAContext.perform(NSSelectorFromString("remoteContextWithOptions:"), with: contextOptions)?.takeUnretainedValue()
        guard let caContext = caContextRaw as? CAContext, caContext.contextId != 0 else {
            reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to create remote CAContext"]))
            return
        }
        let rootLayer = CALayer()
        WallpaperSurfaceGeometry.update(rootLayer, size: destSize, scale: scaleFactor)
        rootLayer.contentsGravity = .resizeAspectFill
        guard let replyObj = createRemoteContextXPC(contextId: caContext.contextId) else {
            reply(nil, NSError(domain: "KeiraWallpaperExtension", code: 3, userInfo: nil)); return
        }
        WallpaperState.shared.installContext(
            ActiveWallpaper(caContext: caContext, contextId: caContext.contextId, rootLayer: rootLayer, renderer: nil, displayID: displayID, videoID: choice, isPreview: acquiredAsPreview, contentIsReady: true),
            for: key,
        )
        WallpaperState.shared.recordContextReuse(for: key)
        reply(replyObj, nil)
        traceLog("  [bisect] CREATED ctx=\(caContext.contextId) display=\(key.displayID) choice=\(choice ?? "nil")")
        bisectShowStill(videoURL: videoURL, cachedStill: cachedStill, rootLayer: rootLayer, for: key)
    }

    private var previousPresentationMode = "default"
    func update(withId id: Any?, request: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        markServed()
        nonisolated(unsafe) let unsafeRequest = request
        nonisolated(unsafe) let handler = self
        let surfaceUUID = extractWallpaperUUID(fromID: id)
        Lifecycle.queue.async { handler.updateBody(surfaceUUID: surfaceUUID, request: unsafeRequest, reply: reply) }
    }

    private func updateBody(surfaceUUID: UUID?, request: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        // Lock/unlock and wake may reuse a CAContext without another acquire.
        // Repair only the surface named by this update, before preview policy
        // filtering; previews still need their own destination-size updates.
        if let surfaceUUID,
           let key = WallpaperState.shared.resolveWallpaperKey(surfaceUUID),
           let context = WallpaperState.shared.context(for: key),
           context.isHostActive {
            let displayGeometry = context.displayID.flatMap {
                WallpaperSurfaceGeometry.displayGeometry(for: $0)
            }
            let previousFrame = context.rootLayer.frame
            if WallpaperSurfaceGeometry.reconcile(
                context.rootLayer, request: request, isPreview: context.isPreview,
                displaySize: displayGeometry?.size, displayScale: displayGeometry?.scale
            ) {
                if let entryID = context.videoID, let entry = VideoLibrary.shared.entry(for: entryID) {
                    if let scene = context.remoteSceneRenderer {
                        scene.updatePresentation(entry, scaling: entry.scaling)
                    } else {
                        RemoteSceneRenderer.updateMediaFraming(entry, in: context.rootLayer)
                    }
                }
                CATransaction.flush()
                extensionLog("  [geometry] update surface=\(surfaceUUID) preview=\(context.isPreview) frame=\(previousFrame) -> \(context.rootLayer.frame) scale=\(context.rootLayer.contentsScale)")
            }
        }

        // Settings owns a separate preview connection whose presentation/activity
        // transitions describe the picker, not the desktop or Lock Screen. Letting
        // those updates mutate process-global state can pause every live surface as
        // the picker idles or closes. Acquisition and updates share Lifecycle.queue,
        // so this per-connection role is stable here.
        let updatedSurfaceIsPreview = surfaceUUID
            .flatMap { WallpaperState.shared.resolveWallpaperKey($0) }
            .flatMap { WallpaperState.shared.context(for: $0)?.isPreview }
            ?? acquiredAsPreview
        guard !updatedSurfaceIsPreview else {
            traceLog("=== UPDATE (preview pid \(connectionPID)) === ignored for global playback policy")
            reply(nil)
            return
        }

        let presentation = WallpaperPresentationRequest(request)
        if let surfaceUUID, let key = WallpaperState.shared.resolveWallpaperKey(surfaceUUID) {
            WallpaperState.shared.updatePresentation(for: key, mode: presentation.mode, activity: presentation.activity)
        }
        WallpaperState.shared.applyPresentationRequest(
            presentation, previousMode: previousPresentationMode, isPreview: false
        )
        let context = WallpaperState.shared.playbackContext
        let presentationMode = context.mode
        let activityState = context.activity
        let prefs = WallpaperPrefs.shared

        // Apple-like ramp when alwaysPauseDesktop is on:
        // desktop → lock = ramp up (start playing), lock → desktop = ramp down (pause).
        // Only ramp when activity is active (suspended = hard pause, process may sleep).
        let modeChanged = presentationMode != previousPresentationMode
        let animated = prefs.alwaysPauseDesktop
            && activityState == "active"
            && modeChanged

        KeiraWallpaperExtension.recomputeAndApplyPolicy(animated: animated)

        if let mode = presentation.mode { previousPresentationMode = mode }
        extensionLog("=== UPDATE (desktop pid \(connectionPID)) === mode: \(presentationMode), activity: \(activityState), locked: \(context.isScreenLocked)")
        reply(nil)
    }

    func invalidate(withId id: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        markServed()
        nonisolated(unsafe) let unsafeID = id
        nonisolated(unsafe) let handler = self
        Lifecycle.queue.async { handler.invalidateBody(id: unsafeID, reply: reply) }
    }

    private func invalidateBody(id: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        // Per-SURFACE teardown, resolved via the WallpaperID UUID learned at acquire. Each
        // surface (Space / lock screen / Settings preview) owns its own context, so we simply
        // tear down THIS surface after a short grace — a re-acquire of the same UUID (display
        // sleep/wake, a quick space revisit, a switch that reuses the id) cancels it. Because
        // teardown is scoped to one surface, it can never black out another Space (the old
        // shared-context cross-kill) and a superseded UUID just cleans up its own orphaned
        // context instead of leaking it.
        guard let uuid = extractWallpaperUUID(fromID: id) else {
            extensionLog("=== INVALIDATE === no UUID in id → ignore (kept \(WallpaperState.shared.activeContextCount) context(s))")
            reply(nil); return
        }
        guard let key = WallpaperState.shared.resolveWallpaperKey(uuid) else {
            extensionLog("=== INVALIDATE === UUID \(uuid) unknown (not ours / already forgotten) → ignore")
            reply(nil); return
        }
        WallpaperState.shared.markContextUnhosted(for: key)
        WallpaperState.shared.forgetWallpaperID(uuid)
        scheduleTeardown(for: key)
        extensionLog("=== INVALIDATE === UUID \(uuid) → tear down surface on display \(key.displayID) in \(Lifecycle.teardownGrace)s unless re-acquired")
        reply(nil)
    }

    func snapshot(withId id: Any?, reply: @escaping @Sendable (Any?, (any Error)?) -> Void) {
        markServed()
        let wallpaperUUID = extractWallpaperUUID(fromID: id)
        let target = WallpaperState.shared.snapshotTarget(for: wallpaperUUID)
        traceLog("=== SNAPSHOT === uuid=\(wallpaperUUID?.uuidString ?? "none") choice=\(target?.videoID ?? "none") size=\(target.map { "\($0.pixelWidth)x\($0.pixelHeight)" } ?? "native")")

        // Get current time from any active renderer for a more representative snapshot
        var currentTime: CMTime?
        WallpaperState.shared.forEachRenderer { renderer in
            currentTime = CMTimebaseGetTime(renderer.timebase)
        }

        Task {
            if let snapshotXPC = await createSnapshotViaRuntime(target: target, currentTime: currentTime) {
                reply(snapshotXPC, nil)
                traceLog("  Snapshot replied (IOSurface)")
            } else {
                reply(nil, nil)
                traceLog("  Snapshot replied (nil)")
            }
        }
    }

    // MARK: - Settings

    func provideSettingsViewModels(withContentTypes _: Any?, reply: @escaping @Sendable (Any?, (any Error)?) -> Void) {
        markServed()
        traceLog("=== PROVIDE SETTINGS VIEW MODELS ===")

        Task {
            if let result = await buildSettingsViewModelsXPC() {
                traceLog("  [Settings] Remapped to \(NSStringFromClass(type(of: result as AnyObject)))")
                reply(result, nil)
            } else {
                traceLog("  [Settings] Build failed, using empty fallback")
                reply(makeEmptyGroupsResponse(), nil)
            }
        }
    }

    // MARK: - Choices

    func addChoiceRequest(withChoiceRequest _: Any?, onBehalfOfProcess _: Any?, reply: @escaping @Sendable (Any?, (any Error)?) -> Void) {
        markServed()
        traceLog("=== ADD CHOICE REQUEST ===")
        reply(nil, nil)
    }

    func removeChoiceRequest(withChoiceRequest _: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        markServed()
        // Both catalogs expose one non-removable tile. Only the publisher
        // can retire an immutable generation after its surfaces acknowledge it.
        reply(nil)
    }

    func selectedChoicesDidChange(for id: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        markServed()
        let choice = WallpaperChoiceRequest(id)
        nonisolated(unsafe) let handler = self
        Lifecycle.queue.async { handler.selectedChoicesDidChangeBody(choice: choice, reply: reply) }
    }

    private func selectedChoicesDidChangeBody(choice: WallpaperChoiceRequest, reply: @escaping @Sendable ((any Error)?) -> Void) {
        let library = VideoLibrary.shared
        let videoID = choice.isCurrent ? library.preferredChoice(fallback: choice.entryID) : choice.entryID
        guard let videoID, library.entry(for: videoID) != nil else {
            extensionLog("  [Choice] Ignoring unavailable selection")
            reply(nil)
            return
        }
        // WallpaperAgent acquires and invalidates each display independently.
        // A selection notification alone cannot identify a surface to replace.
        WallpaperState.shared.currentVideoID = videoID
        WallpaperPrefs.shared.updateCurrentVideo()

        // Invalidate Agent snapshots so the picker re-fetches with the new video.
        if let proxy = agentProxy {
            proxy.invalidateSnapshots { error in
                if let error {
                    extensionLog("  [Choice] invalidateSnapshots error: \(error)")
                }
            }
        }

        reply(nil)
    }

    func invokeContextMenuAction(withMenuItemID _: Any?, groupItemID _: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        // Keira publishes no context menu actions.
        reply(nil)
    }

    // MARK: - Downloads

    func isChoiceDownloaded(with _: Any?, reply: @escaping @Sendable (NSNumber, (any Error)?) -> Void) {
        traceLog("isChoiceDownloaded")
        reply(NSNumber(value: true), nil)
    }

    func download(withChoiceID _: Any?, reply: ((any Error)?) -> Void) -> Any? {
        traceLog("download")
        reply(nil)
        return nil
    }

    func pauseDownload(for _: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        reply(nil)
    }

    func cancelDownload(for _: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        reply(nil)
    }

    func resumeDownload(for _: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        reply(nil)
    }

    func removeDownload(for _: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        reply(nil)
    }

    // MARK: - Migration

    func migrateSelectedChoice(for _: Any?, reply: @escaping @Sendable (Any?, (any Error)?) -> Void) {
        traceLog("migrateSelectedChoice")
        reply(nil, nil)
    }

    func migrate(from _: Any?, to _: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        traceLog("migrate")
        reply(nil)
    }

    // MARK: - Shuffle

    func skipShuffledContent(withId _: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        traceLog("skipShuffledContent")
        reply(nil)
    }

    func canSkipShuffledContent(withId _: Any?, reply: @escaping @Sendable (Bool, (any Error)?) -> Void) {
        traceLog("canSkipShuffledContent")
        reply(false, nil)
    }

    // MARK: - Debug & Notifications

    func handleDebugRequest(for _: Any?, reply: @escaping @Sendable (Any?, (any Error)?) -> Void) {
        traceLog("handleDebugRequest")
        reply(nil, nil)
    }

    func handleNotification(withNamed name: Any?, reply: @escaping @Sendable ((any Error)?) -> Void) {
        traceLog("handleNotification(\(name ?? "nil"))")
        reply(nil)
    }
}

