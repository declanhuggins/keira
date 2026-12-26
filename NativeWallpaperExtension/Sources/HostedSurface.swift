// SPDX-License-Identifier: MIT
import AVFoundation
import Foundation
import os
import QuartzCore

/// WallpaperID identifies the exported context across short-lived XPC
/// connections. Each context owns its decoder, presentation and replies.
@MainActor
final class HostedSurface {
    typealias Reply = @Sendable (AnyObject?, NSError?) -> Void
    let id: UUID
    let display: UInt32
    let preview: Bool
    let remote: CAContext
    let presentation: WallpaperPresentation
    var root: CALayer { presentation.contentRoot }
    var playback = WallpaperPlaybackContext()
    var hosted = true
    var retirement: Task<Void, Never>?
    var pendingReplies: [Reply] = []
    var report: () -> Void = {}
    let store: PublicationStore
    private(set) var installed: PublishedWallpaper?
    private(set) var sceneSession: RemoteSceneSession?
    private var scene: RemoteSceneRenderer?
    private var movie: MoviePlayback?
    private var preparation: Task<Void, Never>?
    private var request = WallpaperVideoStartup()
    private var preparing: PublishedWallpaper?
    private var lastPolicy: PlaybackPolicy?
    private let policy = OSAllocatedUnfairLock(initialState: PlaybackPolicy.paused)
    private var showingMovieFallback = false

    init?(id: UUID, display: UInt32, preview: Bool, size: CGSize, scale: CGFloat, store: PublicationStore) {
        guard let context = CAContext.remoteContext(withOptions: display == 0 ? [:] : ["displayId": display]),
              context.contextId != 0 else { return nil }
        self.id = id
        self.display = display
        self.preview = preview
        self.store = store
        remote = context
        let content = CALayer()
        content.backgroundColor = CGColor(gray: 0, alpha: 1)
        WallpaperSurfaceGeometry.update(content, size: size, scale: scale)
        presentation = WallpaperPresentation(contentRoot: content)
        context.layer = presentation.hostingRoot
    }

    func resize(_ destination: (size: CGSize, scale: CGFloat)?) {
        let geometry = destination ?? (preview ? nil : WallpaperSurfaceGeometry.displayGeometry(for: display))
        if let geometry { WallpaperSurfaceGeometry.update(root, size: geometry.size, scale: geometry.scale) }
    }

    func recover(_ reason: String) {
        guard hosted, !preview else { return }
        let revision = presentation.recovery.request(reason: reason)
        presentation.followUp?.cancel()
        if let trigger = presentation.recovery.takeImmediate(ready: installed != nil, now: CACurrentMediaTime()) {
            refresh(trigger)
        }
        let followUp = DispatchWorkItem { [weak self] in
            guard let self, hosted,
                  let trigger = presentation.recovery.takeSettled(revision: revision, ready: installed != nil,
                                                                    now: CACurrentMediaTime()) else { return }
            refresh(trigger)
        }
        presentation.followUp = followUp
        DispatchQueue.main.asyncAfter(deadline: .now() + WallpaperPresentationRecovery.settleDelay, execute: followUp)
    }

    private func refresh(_ reason: String) {
        remote.layer = presentation.refresh()
        WallpaperSurfaceGeometry.layoutContent(root)
        CATransaction.flush()
        let outer = presentation.hostingRoot
        extensionLog("[presentation-recovery] \(id) \(reason) context=\(remote.contextId) scale=\(root.contentsScale) transportBounds=\(outer.bounds) transportPosition=\(outer.position) transportAnchor=\(outer.anchorPoint)")
    }

    func apply(_ next: PlaybackPolicy, animated: Bool = false) {
        policy.withLock { $0 = next }
        // Repeated hard pauses must still interrupt a pending ramp. Wakes
        // must also reach the decoder when the system missed a sleep event.
        guard next != lastPolicy || !animated else { return }
        lastPolicy = next
        movie?.applyPolicy(next, animated: animated)
        scene?.holdFrame(next == .paused)
    }

    func select(_ entry: PublishedWallpaper) {
        guard hosted else { return }
        if preparing == entry { return }
        cancelPreparation()
        let sameFile = entry.id == installed?.id && entry.filename == installed?.filename && entry.kind == installed?.kind
        if entry.kind == "scene", let session = RemoteSceneBridge.session(
            for: entry.id, displayID: display, store: store
        ) {
            if sameFile, let scene, sceneSession?.matchesPublishedSurface(session) == true {
                scene.updatePresentation(entry, scaling: entry.scaling)
                installed = entry
                ready()
                return
            }
            if installed == nil, let poster = store.image(entry) {
                _ = PosterFrame.install(poster, entry: entry, on: root)
            }
            if let surface = RemoteSceneBridge.surface(for: session),
               let next = RemoteSceneRenderer(surface: surface, rootLayer: root, scaling: entry.scaling,
                                              displayID: display, presentation: entry) {
                retireMedia(keepFrame: true)
                scene = next
                installed = entry
                sceneSession = session
                next.onFirstFrame = { [weak self] in self?.report() }
                next.holdFrame(lastPolicy == .paused)
                ready()
                return
            }
        }
        if sameFile, scene == nil, !showingMovieFallback, movie != nil || !entry.isMovie {
            RemoteSceneRenderer.updateMediaFraming(entry, in: root)
            installed = entry
            ready()
            return
        }
        if !entry.isMovie {
            guard installPoster(entry) else { finishReplies(success: false); return }
            ready()
            return
        }
        let url = entry.id.isEmpty ? store.legacyMovie : store.media(entry, policy: lastPolicy ?? .full)
        guard let url, let ticket = request.begin() else { finishReplies(success: false); return }
        preparing = entry
        if installed == nil, let image = store.image(entry) {
            _ = PosterFrame.install(image, entry: entry, on: root)
        }
        preparation = Task { [weak self, policy] in
            do {
                let candidate = try await MoviePlayback(url: url)
                try Task.checkCancellation()
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    candidate.start(initialPolicy: { policy.withLock { $0 } }, onFailure: { [weak self, weak candidate] in
                        Task { @MainActor in
                            guard let self, let candidate, self.movie === candidate else { return }
                            self.movieFailed()
                        }
                    }) { result in continuation.resume(with: result.mapError { $0 as any Error }) }
                }
                guard let self, hosted, request.finish(ticket) else { candidate.stop(); return }
                preparing = nil
                retireMedia(keepFrame: false)
                movie = candidate
                installed = entry
                candidate.applyPolicy(lastPolicy ?? .paused)
                PosterFrame.display(candidate.layer, entry: entry, on: root)
                ready()
            } catch {
                guard let self, request.finish(ticket) else { return }
                preparing = nil
                // Never acknowledge a failed movie as a successful publication.
                // A cold acquisition can still show the host's full-size poster.
                if installed == nil, installPoster(entry) { ready() }
                else { finishReplies(success: false) }
            }
        }
    }

    private func movieFailed() {
        guard let current = installed else { return }
        if !installPoster(current) { retireMedia(keepFrame: true); installed = nil }
        report()
    }

    private func installPoster(_ entry: PublishedWallpaper) -> Bool {
        guard let image = store.image(entry), PosterFrame.install(image, entry: entry, on: root) else { return false }
        retireMedia(keepFrame: false)
        showingMovieFallback = entry.isMovie
        installed = entry
        return true
    }

    private func ready() {
        if let trigger = presentation.recovery.pendingReason { recover(trigger) }
        CATransaction.flush()
        finishReplies(success: true)
        report()
    }

    func finishReplies(success: Bool) {
        let waiting = pendingReplies
        pendingReplies.removeAll()
        guard !waiting.isEmpty else { return }
        let result = success ? WallpaperKit.context(remote.contextId) : nil
        for reply in waiting { reply(result, result == nil ? CocoaError(.fileReadUnknown) as NSError : nil) }
    }

    var acknowledgement: HostedMediaAcknowledgement? {
        guard hosted, let entry = installed, !entry.id.isEmpty, !showingMovieFallback,
              scene?.hasCompletedFrame != false else { return nil }
        return .init(entryID: entry.id, filename: entry.filename, isPreview: preview)
    }

    var liveScene: HostedSceneAcknowledgement? {
        guard let media = acknowledgement, let session = sceneSession, let surface = session.surfaceID else { return nil }
        return .init(entryID: media.entryID, sessionToken: session.sessionToken, providerPID: session.providerPID,
                     surfaceID: surface, isPreview: preview)
    }

    func snapshot() async -> AnyObject? {
        guard let entry = installed else { return nil }
        var image = store.image(entry)
        if entry.isMovie, let url = entry.id.isEmpty ? store.legacyMovie : store.media(entry) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(
                url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue]
            ))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 8192, height: 8192)
            let time = movie?.positionInLoop ?? .zero
            image = (try? await generator.image(at: time))?.image ?? image
        }
        guard hosted, installed == entry, let image else { return nil }
        return PosterFrame.snapshot(image, entry: entry, viewport: CGSize(
            width: (root.bounds.width * root.contentsScale).rounded(),
            height: (root.bounds.height * root.contentsScale).rounded()
        ))
    }

    private func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
        request.invalidate()
        preparing = nil
    }

    private func retireMedia(keepFrame: Bool) {
        movie?.stop()
        movie = nil
        scene?.stop(retainingLastFrame: keepFrame)
        scene = nil
        sceneSession = nil
        showingMovieFallback = false
    }

    func release() {
        hosted = false
        cancelPreparation()
        presentation.cancelRecovery()
        finishReplies(success: false)
        apply(.paused)
    }

    func close() {
        retirement?.cancel()
        release()
        retireMedia(keepFrame: false)
        remote.layer = nil
        installed = nil
    }
}
