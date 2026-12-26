import AVFoundation
import AppKit
import ImageIO
import OSLog

@MainActor
final class VideoWallpaperRenderer: WallpaperRenderer {
    typealias PlaybackFailureHandler = @MainActor (Error) -> Void
    typealias PosterFrameLoader = @Sendable (URL) async throws -> CGImage
    private static let logger = Logger(subsystem: "com.keiraengine.keira", category: "VideoWallpaperRenderer")

    private let playerView: PlayerLayerView
    private let sourceURL: URL
    private let firstFrameReadinessTimeout: Duration
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var playbackAssetTask: Task<Void, Never>?
    private var preparingContainer = false
    private var currentItemObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var playerStatusObservation: NSKeyValueObservation?
    private var readyForDisplayObservation: NSKeyValueObservation?
    private var failedToPlayObserver: NSObjectProtocol?
    private var firstFrameReadinessTask: Task<Void, Never>?
    private var firstFrameReadinessGeneration: Int?
    private let playbackFailureHandler: PlaybackFailureHandler?
    private var playbackRate = 1.0
    private var observationGeneration = 0
    private var playbackReadinessGeneration = 0
    private var isPlaybackRequested = false
    private var hasDisplayedFirstFrame = false
    private var hasReportedPlaybackFailure = false
    private var posterPreparationTask: Task<Void, Never>?
    private var posterDeadlineTask: Task<Void, Never>?
    private var posterPreparationGeneration = 0

    var view: NSView { playerView }
    var isShowingStaticFallbackForTesting: Bool { playerView.isShowingFallback }
    var hasActiveFirstFrameReadinessDeadlineForTesting: Bool {
        firstFrameReadinessTask != nil
    }
    var observationGenerationForTesting: Int { observationGeneration }
    var playbackReadinessGenerationForTesting: Int { playbackReadinessGeneration }
    var fallbackContentsGravityForTesting: CALayerContentsGravity {
        playerView.fallbackContentsGravity
    }
    var fallbackPixelSizeForTesting: CGSize? {
        playerView.fallbackImage.map { CGSize(width: $0.width, height: $0.height) }
    }
    var playbackTimeForTesting: Double { player?.currentTime().seconds ?? 0 }
    var playbackRateForTesting: Float { player?.rate ?? 0 }
    var hasDisplayableVideoFrameForTesting: Bool { playerView.playerLayer.isReadyForDisplay }
    var posterPreparationTaskForTesting: Task<Void, Never>? { posterPreparationTask }
    var posterPreparationGenerationForTesting: Int { posterPreparationGeneration }

    init(
        url: URL,
        scaling: WallpaperScaling,
        muted: Bool,
        preferredMaximumResolution: CGSize? = nil,
        fallbackImageURL: URL? = nil,
        firstFrameReadinessTimeout: Duration = .seconds(8),
        posterPreparationTimeout: Duration = .seconds(8),
        posterFrameLoader: @escaping PosterFrameLoader = VideoWallpaperRenderer.loadNativePoster,
        playbackFailureHandler: PlaybackFailureHandler? = nil
    ) throws {
        sourceURL = url
        self.firstFrameReadinessTimeout = firstFrameReadinessTimeout
        self.playbackFailureHandler = playbackFailureHandler
        playerView = PlayerLayerView()
        playerView.setScaling(scaling)
        if let fallbackImageURL,
           let fallbackImage = Self.validatedFallbackImage(at: fallbackImageURL) {
            playerView.fallbackImage = fallbackImage
        }

        let ext = url.pathExtension.lowercased()
        let prepareContainer = LocalVideoPlayback.Container(extension: ext) != nil
        guard Self.isSupportedSource(url),
              Self.supportedVideoExtensions.contains(ext) || (prepareContainer && (try? LocalVideoPlayback.openMovie(url)) != nil) else {
            if playerView.showFallback() {
                return
            }
            throw WallpaperRendererError.unplayableVideo(url)
        }

        let player = AVQueuePlayer()
        player.actionAtItemEnd = .none
        player.isMuted = muted

        playerView.player = player

        self.player = player
        observePlayback(player: player, sourceURL: url)
        preparingContainer = prepareContainer
        playbackAssetTask = Task { [weak self] in
            let playbackURL: URL
            do {
                playbackURL = prepareContainer ? try await LocalVideoPlayback.shared.playableURL(url) : url
            } catch {
                guard !Task.isCancelled else { return }
                self?.handlePlaybackFailure(error)
                return
            }
            guard !Task.isCancelled else { return }
            if prepareContainer {
                self?.preparingContainer = false
                self?.preparePoster(from: playbackURL, timeout: posterPreparationTimeout, loader: posterFrameLoader)
                if let self { self.armFirstFrameReadinessDeadlineIfNeeded(generation: self.playbackReadinessGeneration) }
            }
            let asset = await VideoWallpaperColorPolicy.playbackAsset(for: playbackURL)
            guard let self, !Task.isCancelled, let player = self.player else { return }
            self.playbackAssetTask = nil
            let item = AVPlayerItem(asset: asset)
            if let preferredMaximumResolution {
                item.preferredMaximumResolution = preferredMaximumResolution
            }
            self.looper = AVPlayerLooper(player: player, templateItem: item)
            if self.isPlaybackRequested {
                player.rate = Float(self.playbackRate)
            }
        }
        if !prepareContainer {
            preparePoster(from: url, timeout: posterPreparationTimeout, loader: posterFrameLoader)
        }
    }

    func play() {
        if !isPlaybackRequested {
            playbackReadinessGeneration &+= 1
        }
        isPlaybackRequested = true
        if looper != nil, player?.rate != Float(playbackRate) {
            player?.rate = Float(playbackRate)
        }
        armFirstFrameReadinessDeadlineIfNeeded(
            generation: playbackReadinessGeneration
        )
    }

    func pause() {
        isPlaybackRequested = false
        cancelFirstFrameReadinessDeadline()
        player?.pause()
    }

    func stopAndRelease() {
        cancelPosterPreparation()
        releasePlayer()
        playerView.fallbackImage = nil
    }

    func setMuted(_ muted: Bool) {
        player?.isMuted = muted
    }

    func setScaling(_ scaling: WallpaperScaling) {
        playerView.setScaling(scaling)
    }

    func setVolume(_ volume: Double) {
        player?.volume = Float(min(1, max(0, volume)))
    }

    func setPlaybackRate(_ rate: Double) {
        playbackRate = min(2, max(0.25, rate))
        // A buffering or looping player may momentarily report zero. Use
        // playback intent so a rate edit can recover it without undoing Pause.
        if isPlaybackRequested, looper != nil, player?.rate != Float(playbackRate) {
            player?.rate = Float(playbackRate)
        }
    }

    func applyUserProperties(_ properties: [String: JSONValue]) {}

    private func observePlayback(
        player: AVQueuePlayer,
        sourceURL: URL
    ) {
        currentItemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.rebindCurrentItemObservations(sourceURL: sourceURL)
            }
        }
        playerStatusObservation = player.observe(\.status, options: [.initial, .new]) { [weak self] player, _ in
            guard player.status == .failed else { return }
            let error = player.error ?? WallpaperRendererError.unplayableVideo(sourceURL)
            Task { @MainActor [weak self] in
                self?.handlePlaybackFailure(error)
            }
        }
        rebindCurrentItemObservations(sourceURL: sourceURL)
    }

    private func rebindCurrentItemObservations(sourceURL: URL) {
        observationGeneration &+= 1
        let generation = observationGeneration
        stopObservingCurrentItem()
        if !hasDisplayedFirstFrame {
            playerView.coverVideoWithFallback()
        }

        armFirstFrameReadinessDeadlineIfNeeded(
            generation: playbackReadinessGeneration
        )

        guard let item = player?.currentItem else { return }
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let error = item.error ?? WallpaperRendererError.unplayableVideo(sourceURL)
            Task { @MainActor [weak self] in
                guard self?.observationGeneration == generation else { return }
                self?.handlePlaybackFailure(error)
            }
        }
        readyForDisplayObservation = playerView.playerLayer.observe(
            \.isReadyForDisplay,
            options: [.initial, .new]
        ) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor [weak self] in
                self?.handleFirstFrameReady(generation: generation)
            }
        }
        failedToPlayObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.observationGeneration == generation else { return }
                self?.handlePlaybackFailure(WallpaperRendererError.unplayableVideo(sourceURL))
            }
        }
    }

    private func armFirstFrameReadinessDeadlineIfNeeded(generation: Int) {
        guard isPlaybackRequested,
              !preparingContainer,
              player != nil,
              !hasDisplayedFirstFrame,
              !hasReportedPlaybackFailure else { return }
        guard firstFrameReadinessGeneration != generation else { return }

        cancelFirstFrameReadinessDeadline()
        firstFrameReadinessGeneration = generation
        let timeout = firstFrameReadinessTimeout
        firstFrameReadinessTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            self?.handleFirstFrameReadinessDeadline(generation: generation)
        }
    }

    private func handleFirstFrameReady(generation: Int) {
        guard observationGeneration == generation,
              player != nil,
              !hasReportedPlaybackFailure else { return }
        hasDisplayedFirstFrame = true
        cancelPosterPreparation()
        cancelFirstFrameReadinessDeadline()
        playerView.revealVideoIfReady()
    }

    private func handleFirstFrameReadinessDeadline(generation: Int) {
        guard playbackReadinessGeneration == generation,
              firstFrameReadinessGeneration == generation,
              player != nil,
              isPlaybackRequested,
              !hasDisplayedFirstFrame,
              !hasReportedPlaybackFailure else { return }
        // The KVO delivery itself can be delayed behind main-actor work. Consult
        // the layer once more at the boundary so a frame that is already usable
        // wins the race against the watchdog.
        if playerView.playerLayer.isReadyForDisplay {
            handleFirstFrameReady(generation: observationGeneration)
            return
        }
        cancelFirstFrameReadinessDeadline()
        handlePlaybackFailure(
            WallpaperRendererError.videoWallpaperFailed(
                sourceURL,
                "AVFoundation did not produce a displayable first frame before its readiness deadline"
            )
        )
    }

    private func cancelFirstFrameReadinessDeadline() {
        firstFrameReadinessTask?.cancel()
        firstFrameReadinessTask = nil
        firstFrameReadinessGeneration = nil
    }

    func expireFirstFrameReadinessDeadlineForTesting(generation: Int? = nil) {
        handleFirstFrameReadinessDeadline(
            generation: generation ?? playbackReadinessGeneration
        )
    }

    func confirmFirstFrameReadyForTesting(generation: Int? = nil) {
        handleFirstFrameReady(generation: generation ?? observationGeneration)
    }

    private func handlePlaybackFailure(_ error: Error) {
        guard player != nil, !hasReportedPlaybackFailure else { return }
        hasReportedPlaybackFailure = true
        let retainedStaticFallback = playerView.showFallback()
        releasePlayer()
        // A validated authored preview is a complete degraded-mode renderer,
        // not a terminal desktop failure. Keeping this host alive also lets the
        // system-wallpaper, Screen Saver, and native publication tasks finish
        // committing that same full-quality still. Without a safe poster there
        // is no useful renderer left, so propagate the failure as before.
        if !retainedStaticFallback {
            playbackFailureHandler?(error)
        }
    }

    private func releasePlayer() {
        playbackAssetTask?.cancel()
        playbackAssetTask = nil
        isPlaybackRequested = false
        observationGeneration &+= 1
        playbackReadinessGeneration &+= 1
        cancelFirstFrameReadinessDeadline()
        currentItemObservation?.invalidate()
        currentItemObservation = nil
        stopObservingCurrentItem()
        playerStatusObservation?.invalidate()
        playerStatusObservation = nil
        player?.pause()
        looper?.disableLooping()
        looper = nil
        playerView.player = nil
        player = nil
    }

    private func stopObservingCurrentItem() {
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        readyForDisplayObservation?.invalidate()
        readyForDisplayObservation = nil
        if let failedToPlayObserver {
            NotificationCenter.default.removeObserver(failedToPlayObserver)
            self.failedToPlayObserver = nil
        }
    }

    private static let supportedVideoExtensions: Set<String> = ["m4v", "mov", "mp4"]

    /// A paused startup still needs display-quality pixels. AVPlayer may never
    /// become ready while paused, so prepare this independently of play/pause
    /// and keep the tiny catalog preview only until a real frame is available.
    private func preparePoster(from url: URL, timeout: Duration, loader: @escaping PosterFrameLoader) {
        cancelPosterPreparation()
        let generation = posterPreparationGeneration
        posterPreparationTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let image = try? await loader(url)
            guard let self, !Task.isCancelled,
                  self.posterPreparationGeneration == generation else { return }
            self.posterDeadlineTask?.cancel()
            self.posterDeadlineTask = nil
            self.posterPreparationTask = nil
            guard !self.hasDisplayedFirstFrame, let image,
                  Self.isBoundedImageSize(width: image.width, height: image.height) else { return }
            self.playerView.fallbackImage = image
            self.playerView.coverVideoWithFallback()
            Self.logger.info("Prepared desktop poster \(image.width, privacy: .public)x\(image.height, privacy: .public); playbackRequested=\(self.isPlaybackRequested, privacy: .public)")
        }
        posterDeadlineTask = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.posterPreparationGeneration == generation else { return }
            self.cancelPosterPreparation()
        }
    }

    private func cancelPosterPreparation() {
        posterPreparationGeneration &+= 1
        posterPreparationTask?.cancel()
        posterPreparationTask = nil
        posterDeadlineTask?.cancel()
        posterDeadlineTask = nil
    }

    func expirePosterPreparationForTesting(generation: Int) {
        guard posterPreparationGeneration == generation else { return }
        cancelPosterPreparation()
    }

    nonisolated static func loadNativePoster(from url: URL) async throws -> CGImage {
        try Task.checkCancellation()
        guard isSupportedSource(url) else { throw WallpaperRendererError.unplayableVideo(url) }
        let asset = await VideoWallpaperColorPolicy.playbackAsset(for: url)
        try Task.checkCancellation()
        let request = NativeVideoPosterRequest(asset: asset, sourceURL: url)
        return try await withTaskCancellationHandler {
            try await request.image()
        } onCancel: {
            request.cancel()
        }
    }

    private nonisolated static func isBoundedImageSize(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= 16_384 && height <= 16_384
            && Int64(width) * Int64(height) <= 67_108_864
    }

    private nonisolated static func isSupportedSource(_ url: URL) -> Bool {
        isSafeRegularFile(url) || AppleAerialVideoSourcePolicy.allows(url)
    }

    private nonisolated static func isSafeRegularFile(_ url: URL) -> Bool {
        guard url.isFileURL, url.path.hasPrefix("/"),
              let values = try? url.resourceValues(forKeys: [
                  .isRegularFileKey,
                  .isSymbolicLinkKey,
              ]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private static func validatedFallbackImage(at url: URL) -> CGImage? {
        guard isSafeRegularFile(url),
              let source = CGImageSourceCreateWithURL(url as CFURL, [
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
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return image
    }
}

/// AVFoundation permits cancelling asset loads and image generation from a
/// different thread. All configuration/decode work stays in image(); the only
/// concurrent operation on these framework objects is their cancellation API.
private final class NativeVideoPosterRequest: @unchecked Sendable {
    private let asset: AVAsset
    private let generator: AVAssetImageGenerator
    private let sourceURL: URL

    init(asset: AVAsset, sourceURL: URL) {
        self.asset = asset
        self.sourceURL = sourceURL
        generator = AVAssetImageGenerator(asset: asset)
    }

    func image() async throws -> CGImage {
        try Task.checkCancellation()
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw WallpaperRendererError.unplayableVideo(sourceURL)
        }
        try Task.checkCancellation()
        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        let transformedSize = naturalSize.applying(transform)
        let width = abs(transformedSize.width)
        let height = abs(transformedSize.height)
        guard width.isFinite, height.isFinite,
              width > 0, height > 0, width <= 16_384, height <= 16_384,
              width * height <= 67_108_864 else {
            throw WallpaperRendererError.unplayableVideo(sourceURL)
        }
        try Task.checkCancellation()
        generator.appliesPreferredTrackTransform = true
        // Bound decoding to validated source dimensions, not the reduced motion
        // render scale or the catalog's thumbnail size.
        generator.maximumSize = CGSize(width: width, height: height)
        return try await generator.image(at: .zero).image
    }

    func cancel() {
        asset.cancelLoading()
        generator.cancelAllCGImageGeneration()
    }
}

@MainActor
private final class PlayerLayerView: NSView {
    fileprivate let playerLayer = AVPlayerLayer()
    private let fallbackLayer = CALayer()
    private var retainedFallbackImage: CGImage?

    var fallbackImage: CGImage? {
        get { retainedFallbackImage }
        set {
            retainedFallbackImage = newValue
            fallbackLayer.contents = newValue
            if newValue == nil {
                fallbackLayer.isHidden = true
            }
        }
    }

    var isShowingFallback: Bool {
        retainedFallbackImage != nil && !fallbackLayer.isHidden
    }

    var fallbackContentsGravity: CALayerContentsGravity {
        fallbackLayer.contentsGravity
    }

    var player: AVPlayer? {
        get { playerLayer.player }
        set {
            playerLayer.player = newValue
            if newValue != nil {
                playerLayer.isHidden = false
                coverVideoWithFallback()
            } else {
                playerLayer.isHidden = true
            }
        }
    }

    func setScaling(_ scaling: WallpaperScaling) {
        switch scaling {
        case .fill:
            playerLayer.videoGravity = .resizeAspectFill
            fallbackLayer.contentsGravity = .resizeAspectFill
        case .free, .fit:
            playerLayer.videoGravity = .resizeAspect
            fallbackLayer.contentsGravity = .resizeAspect
        case .stretch:
            playerLayer.videoGravity = .resize
            fallbackLayer.contentsGravity = .resize
        case .center:
            playerLayer.videoGravity = .resizeAspect
            fallbackLayer.contentsGravity = .center
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
        fallbackLayer.isHidden = true
        fallbackLayer.magnificationFilter = .linear
        fallbackLayer.minificationFilter = .trilinear
        layer?.addSublayer(fallbackLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        fallbackLayer.frame = bounds
        fallbackLayer.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    func coverVideoWithFallback() {
        guard retainedFallbackImage != nil else { return }
        fallbackLayer.isHidden = false
    }

    func revealVideoIfReady() {
        guard playerLayer.isReadyForDisplay else { return }
        playerLayer.isHidden = false
        fallbackLayer.isHidden = true
    }

    @discardableResult
    func showFallback() -> Bool {
        guard retainedFallbackImage != nil else { return false }
        playerLayer.isHidden = true
        fallbackLayer.isHidden = false
        return true
    }
}
