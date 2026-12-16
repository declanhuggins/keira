import AVFoundation
import Foundation
import os

/// Applies Keira selections to the extension's already-hosted surfaces. Keeping
/// the provider and its CAContexts alive avoids WallpaperAgent teardown during
/// routine changes, while still updating desktop, Spaces, previews, and Lock Screen.
final class ActiveSelectionCoordinator: Sendable {
    static let shared = ActiveSelectionCoordinator()

    private let generation = OSAllocatedUnfairLock(initialState: UUID())

    private init() {}

    /// Resolve the latest generation on the lifecycle queue. Another
    /// publication can supersede a notification while it waits for this queue.
    func applyCurrentSelection() {
        guard let entry = VideoLibrary.shared.refreshActiveSelectionEntry() else {
            extensionLog("  [Selection] Active selection handoff is unavailable")
            return
        }
        let entryID = entry.id

        let currentGeneration = UUID()
        generation.withLock { $0 = currentGeneration }
        let state = WallpaperState.shared
        state.currentVideoID = entryID

        let contexts = state.activeContexts()
        let hostedContextCount = contexts.count(where: { $0.1.isHostActive })
        extensionLog("  [Selection] Applying \(entryID) in place to \(contexts.count) retained / \(hostedContextCount) hosted surface(s)")
        guard !contexts.isEmpty else {
            // There is nothing in-process that an in-place update can affect. Do not
            // publish the selection as active: the companion must reacquire a surface
            // from WallpaperAgent before the extension can truthfully acknowledge it.
            WallpaperPrefs.shared.setActive(false)
            extensionLog("  [Selection] No hosted surfaces; native reacquisition is required for \(entryID)")
            return
        }
        if hostedContextCount == 0 {
            // Still prepare retained grace-period contexts for a possible re-acquire,
            // but keep the extension's outward state inactive until that happens.
            WallpaperPrefs.shared.setActive(false)
            extensionLog("  [Selection] Only unhosted retained surfaces exist; native reacquisition is required for \(entryID)")
        }

        for (key, context) in contexts {
            // A drag only changes metadata. Keep the decoder, timebase and
            // currently displayed pixels when the media generation is unchanged.
            if entry.kind != "scene", context.contentIsReady, !context.rendererPending,
               context.videoID == entryID, context.mediaFilename == entry.filename,
               context.remoteSceneRenderer == nil, entry.kind == "image" || context.renderer != nil {
                context.renderer?.setVideoGravity(RemoteSceneBridge.videoGravity(for: entry.scaling))
                RemoteSceneRenderer.updateMediaFraming(entry, in: context.rootLayer)
                recordActiveStateIfHosted(key)
                continue
            }
            if installSpecialContent(entry: entry, entryID: entryID, key: key, context: context) {
                continue
            }
            installVideo(
                entryID: entryID,
                key: key,
                context: context,
                generation: currentGeneration
            )
        }
    }

    private func installSpecialContent(
        entry: VideoEntry,
        entryID: String,
        key: DisplayKey,
        context: ActiveWallpaper
    ) -> Bool {
        let sceneSession = entry.kind == "scene"
            ? RemoteSceneBridge.session(for: entryID, displayID: context.displayID)
            : nil

        if let sceneSession,
           WallpaperState.shared.updateRemoteScenePresentation(
               entry,
               session: sceneSession,
               for: key
           ) {
            recordActiveStateIfHosted(key)
            return true
        }

        if let session = sceneSession,
           let surface = RemoteSceneBridge.surface(for: session),
           let renderer = RemoteSceneBridge.installSurface(
               surface,
               in: context.rootLayer,
               scaling: entry.scaling,
               displayID: context.displayID,
               presentation: entry
           ) {
            WallpaperState.shared.setRemoteSceneRenderer(
                renderer,
                videoID: entryID,
                session: session,
                for: key
            )?.stop()
            recordActiveStateIfHosted(key)
            return true
        }

        if (entry.kind == "image" || entry.kind == "scene"),
           let image = RemoteSceneBridge.image(for: entry),
           RemoteSceneBridge.installImage(image, in: context.rootLayer, presentation: entry) {
            WallpaperState.shared.setRemoteSceneRenderer(
                nil,
                videoID: entryID,
                session: nil,
                for: key
            )?.stop()
            recordActiveStateIfHosted(key)
            return true
        }
        return false
    }

    private func installVideo(
        entryID: String,
        key: DisplayKey,
        context: ActiveWallpaper,
        generation currentGeneration: UUID
    ) {
        guard let videoURL = VideoLibrary.shared.videoURL(forChoice: entryID) else { return }
        let gravity = RemoteSceneBridge.videoGravity(
            for: VideoLibrary.shared.entry(for: entryID)?.scaling
        )
        let selector = makeVariantSelector(choice: entryID, fallback: videoURL)

        if let renderer = context.renderer, context.contentIsReady {
            renderer.setVideoGravity(gravity)
            renderer.switchVideo(to: videoURL) { result in
                switch result {
                case .success:
                    guard self.generation.withLock({ $0 == currentGeneration }) else { return }
                    renderer.variantSelector = selector
                    // Publish the new ID only after the replacement clip has yielded
                    // and enqueued a real first frame. Until then liveness continues
                    // to describe the last-known-good displayed wallpaper.
                    guard WallpaperState.shared.updateVideoID(entryID, for: key, renderer: renderer) else { return }
                    self.recordActiveStateIfHosted(key)
                case let .failure(failure):
                    guard self.generation.withLock({ $0 == currentGeneration }) else { return }
                    extensionLog("  [Selection] In-place video switch failed: \(failure.localizedDescription)")
                }
            }
            return
        }

        guard let claim = WallpaperState.shared.claimRendererCreate(for: key) else { return }
        let boxedRoot = SendableBox(value: context.rootLayer)
        let still = loadCachedSnapshotImage(forChoice: entryID)
            ?? VideoLibrary.shared.entry(for: entryID)
                .flatMap { VideoLibrary.shared.fullQualityFallbackImage(for: $0) }
        Task { [boxedRoot, videoURL, still, selector, key, entryID, gravity, currentGeneration] in
            let renderer: VideoRenderer
            do {
                renderer = try await VideoRenderer.create(
                    rootLayer: boxedRoot.value,
                    videoURL: videoURL,
                    stillImage: still,
                    videoGravity: gravity
                )
            } catch {
                extensionLog("  [Selection] Renderer create failed: \(error)")
                WallpaperState.shared.clearRendererPending(for: key, claim: claim)
                return
            }
            guard self.generation.withLock({ $0 == currentGeneration }) else {
                renderer.stop()
                WallpaperState.shared.clearRendererPending(for: key, claim: claim)
                return
            }
            renderer.variantSelector = selector
            renderer.start(initialPolicy: {
                KEIRAWallpaperExtension.currentPlaybackPolicy(forDisplayID: key.displayID)
            }) { result in
                switch result {
                case .success:
                    guard self.generation.withLock({ $0 == currentGeneration }) else {
                        WallpaperState.shared.clearRendererPending(for: key, claim: claim)
                        // Completion runs on the renderer's own queue. Hop away before
                        // calling stop(), which synchronously joins that queue.
                        Lifecycle.queue.async { renderer.stop() }
                        return
                    }
                    guard WallpaperState.shared.setRenderer(renderer, videoID: entryID, for: key, claim: claim) else { return }
                    self.recordActiveStateIfHosted(key)
                case let .failure(failure):
                    extensionLog("  [Selection] Renderer startup failed: \(failure.localizedDescription)")
                    WallpaperState.shared.clearRendererPending(for: key, claim: claim)
                }
            }
        }
    }

    private func recordActiveStateIfHosted(_ key: DisplayKey) {
        guard WallpaperState.shared.isContextHosted(for: key) else { return }
        WallpaperPrefs.shared.setActive(true)
    }
}
