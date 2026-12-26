import AVFoundation
import CoreMedia
import os

final class VideoRenderer: @unchecked Sendable {
    /// A startup failure is deliberately value-typed and Sendable so the render
    /// queue can report a precise result back to an XPC acquisition without
    /// smuggling AVFoundation objects across queues.
    enum PlaybackFailure: Error, LocalizedError, Sendable, Equatable {
        case rendererReleased(String)
        case stopped(String)
        case videoTrackUnavailable(String)
        case switchSuperseded(String, String)
        case readerCreationFailed(String, String)
        case readerRejectedOutput(String)
        case readerStartFailed(String, String)
        case firstFrameUnavailable(String, String)
        case operationTimedOut(String, String)

        var errorDescription: String? {
            switch self {
            case let .rendererReleased(assetName):
                "Renderer was released before playback started for \(assetName)"
            case let .stopped(assetName):
                "Renderer was stopped before playback started for \(assetName)"
            case let .videoTrackUnavailable(assetName):
                "No AVFoundation-compatible video track is available in \(assetName)"
            case let .switchSuperseded(assetName, replacementName):
                "Switch to \(assetName) was superseded by \(replacementName)"
            case let .readerCreationFailed(assetName, reason):
                "Could not create an AVAssetReader for \(assetName): \(reason)"
            case let .readerRejectedOutput(assetName):
                "AVAssetReader rejected the video output for \(assetName)"
            case let .readerStartFailed(assetName, reason):
                "AVAssetReader could not start reading \(assetName): \(reason)"
            case let .firstFrameUnavailable(assetName, reason):
                "AVAssetReader produced no first video frame for \(assetName): \(reason)"
            case let .operationTimedOut(assetName, operation):
                "Timed out while \(operation) for \(assetName)"
            }
        }
    }

    /// Completion callbacks cross AVFoundation, the renderer's serial queue, and an
    /// independent deadline queue. Keeping the winner behind one lock guarantees an
    /// XPC acquire/switch is answered exactly once even when a blocked AVFoundation
    /// call returns after its deadline has already failed the request.
    private final class CompletionGate: @unchecked Sendable {
        private struct State: @unchecked Sendable {
            var completion: (@Sendable (Result<Void, PlaybackFailure>) -> Void)?
            var isResolved = false
        }

        private let lock: OSAllocatedUnfairLock<State>

        init(_ completion: (@Sendable (Result<Void, PlaybackFailure>) -> Void)?) {
            lock = OSAllocatedUnfairLock(initialState: State(completion: completion))
        }

        var isResolved: Bool {
            lock.withLock { $0.isResolved }
        }

        @discardableResult
        func resolve(_ result: Result<Void, PlaybackFailure>) -> Bool {
            let resolution = lock.withLock { state -> (Bool, (@Sendable (Result<Void, PlaybackFailure>) -> Void)?) in
                guard !state.isResolved else { return (false, nil) }
                state.isResolved = true
                let completion = state.completion
                state.completion = nil
                return (true, completion)
            }
            guard resolution.0 else { return false }
            resolution.1?(result)
            return true
        }
    }

    /// Heap-backed state keeps a late AVFoundation callback safe after the bounded
    /// blocking wait returns. (Capturing a stack local here would be a data race.)
    private final class AssetTrackBox: @unchecked Sendable {
        let value: AVAssetTrack
        init(_ value: AVAssetTrack) { self.value = value }
    }

    private final class BlockingTrackLoad: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: Result<AssetTrackBox, PlaybackFailure>?.none)
        let semaphore = DispatchSemaphore(value: 0)

        @discardableResult
        func resolve(_ result: Result<AssetTrackBox, PlaybackFailure>) -> Bool {
            let won = lock.withLock { state -> Bool in
                guard state == nil else { return false }
                state = result
                return true
            }
            if won { semaphore.signal() }
            return won
        }

        var result: Result<AssetTrackBox, PlaybackFailure>? {
            lock.withLock { $0 }
        }
    }

    private final class AsyncTrackLoad: @unchecked Sendable {
        private struct State: @unchecked Sendable {
            var continuation: CheckedContinuation<AssetTrackBox, any Error>?
        }

        private let lock: OSAllocatedUnfairLock<State>

        init(_ continuation: CheckedContinuation<AssetTrackBox, any Error>) {
            lock = OSAllocatedUnfairLock(initialState: State(continuation: continuation))
        }

        func resolve(_ result: Result<AssetTrackBox, any Error>) {
            let continuation = lock.withLock { state -> CheckedContinuation<AssetTrackBox, any Error>? in
                let continuation = state.continuation
                state.continuation = nil
                return continuation
            }
            continuation?.resume(with: result)
        }
    }

    private static let operationDeadline: TimeInterval = 5
    private static let deadlineQueue = DispatchQueue(
        label: "video-renderer-deadlines",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private static func armDeadline(
        for gate: CompletionGate,
        assetName: String,
        operation: String
    ) {
        deadlineQueue.asyncAfter(deadline: .now() + operationDeadline) {
            gate.resolve(.failure(.operationTimedOut(assetName, operation)))
        }
    }

    /// Process-wide instance counter so log lines can be attributed to a specific
    /// renderer object (to catch stale/duplicate renderers from acquire races).
    private static let idCounter = OSAllocatedUnfairLock(initialState: 0)
    let debugID: Int = VideoRenderer.idCounter.withLock { $0 += 1; return $0 }

    let displayLayer: AVSampleBufferDisplayLayer
    let timebase: CMTimebase
    private let renderer: AVSampleBufferVideoRenderer
    private let stillFrameLayer: CALayer
    private var asset: AVURLAsset
    private var videoTrack: AVAssetTrack
    private let queue = DispatchQueue(label: "video-renderer", qos: .userInitiated)
    private var isRunning = true
    private var isPaused = false
    private var currentPolicy: PlaybackPolicy = .full
    private var rampTimer: (any DispatchSourceTimer)?
    private var deepPauseTimer: (any DispatchSourceTimer)?
    private var rampGeneration: UInt64 = 0
    private var deepPauseGeneration: UInt64 = 0

    private var currentReader: AVAssetReader?
    private var currentOutput: AVAssetReaderTrackOutput?
    private var nextReader: AVAssetReader?
    private var nextOutput: AVAssetReaderTrackOutput?

    private struct SwitchRequest {
        let targetURL: URL
        let gate: CompletionGate
    }

    /// The last asset that verifiably enqueued a frame. A failed switch rolls back
    /// to this pair while the old displayed image remains held by the renderer.
    private var lastKnownGoodAsset: AVURLAsset
    private var lastKnownGoodTrack: AVAssetTrack
    private var pendingSwitch: SwitchRequest?
    private var rollbackInProgress = false

    /// A renderer `flush` (decoder reset) is the one async hop in the pipeline, and
    /// TWO overlapping flushes corrupt the renderer (rapid-switch breakage). These two
    /// flags — touched ONLY on `queue` — serialize it: at most one flush is ever in
    /// flight, and a switch arriving during a flush is coalesced, so when the flush
    /// completes we restart once to whatever the latest selected asset is.
    private var flushInFlight = false
    private var restartPending = false

    /// Diagnostic: number of remaining feed-loop ticks to log after a restart.
    private var feedLogBudget = 0

    // Gapless looping state.
    // ptsOffset accumulates across loops so both DTS and PTS are monotonically increasing.
    // lastEnqueuedEnd tracks the highest sample end time (max, not last — handles B-frames).
    private var ptsOffset: CMTime = .zero
    private var lastEnqueuedEnd: CMTime = .zero

    /// Called at each loop boundary to select the video URL for the next iteration.
    var variantSelector: (@Sendable () -> URL)?

    static func create(
        rootLayer: CALayer,
        videoURL: URL,
        stillImage: CGImage? = nil,
        videoGravity: AVLayerVideoGravity = .resizeAspectFill,
    ) async throws -> VideoRenderer {
        let asset = AVURLAsset(url: videoURL)
        let track = try await loadFirstVideoTrack(asset)

        let displayLayer = AVSampleBufferDisplayLayer()
        displayLayer.videoGravity = videoGravity
        WallpaperSurfaceGeometry.fit(displayLayer, to: rootLayer)
        // Opaque: the per-surface context fix (each Space/lock surface owns its own
        // CAContext) is what stops the black, not this layer's opacity. Leaving the
        // layer non-opaque only adds a per-frame blend against what's behind it, which
        // makes the layer visibly blink while the compositor rebuilds it during a
        // switch. Opaque keeps the switch seamless.
        displayLayer.isOpaque = true
        // Keep AVFoundation's default video compositing rather than overriding
        // its private compositor policy. Toggling that override can reset a
        // stale presentation, but is not a geometry or lifecycle repair.
        // start() gates acquisition on the first enqueued frame, so startup does
        // not need that private override to hide an empty video layer.
        // Added to the tree in init() inside an action-free transaction (below).

        return VideoRenderer(
            rootLayer: rootLayer,
            displayLayer: displayLayer,
            asset: asset,
            videoTrack: track,
            stillImage: stillImage,
        )
    }

    /// AVFoundation's async property load has no useful caller-controlled deadline.
    /// Race its callback against our own queue so renderer creation cannot leave an
    /// XPC acquire suspended forever. A late callback loses the continuation gate.
    private static func loadFirstVideoTrack(_ asset: AVURLAsset) async throws -> AVAssetTrack {
        let box: AssetTrackBox = try await withCheckedThrowingContinuation { continuation in
            let load = AsyncTrackLoad(continuation)
            let assetName = asset.url.lastPathComponent
            asset.loadTracks(withMediaType: .video) { tracks, error in
                if let track = tracks?.first {
                    load.resolve(.success(AssetTrackBox(track)))
                } else if let error {
                    load.resolve(.failure(error))
                } else {
                    load.resolve(.failure(PlaybackFailure.videoTrackUnavailable(assetName)))
                }
            }
            deadlineQueue.asyncAfter(deadline: .now() + operationDeadline) {
                load.resolve(.failure(PlaybackFailure.operationTimedOut(
                    assetName,
                    "loading the video track"
                )))
            }
        }
        return box.value
    }

    private init(
        rootLayer: CALayer,
        displayLayer: AVSampleBufferDisplayLayer,
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        stillImage: CGImage?,
    ) {
        self.displayLayer = displayLayer
        self.renderer = displayLayer.sampleBufferRenderer
        self.asset = asset
        self.videoTrack = videoTrack
        self.lastKnownGoodAsset = asset
        self.lastKnownGoodTrack = videoTrack

        self.stillFrameLayer = CALayer()
        WallpaperSurfaceGeometry.fit(stillFrameLayer, to: rootLayer)
        stillFrameLayer.contentsGravity = displayLayer.videoGravity == .resize
            ? .resize
            : displayLayer.videoGravity == .resizeAspect
            ? .resizeAspect
            : .resizeAspectFill
        stillFrameLayer.contentsScale = rootLayer.contentsScale
        stillFrameLayer.opacity = 0
        stillFrameLayer.name = "keira.stillFrame"

        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &tb,
        )
        self.timebase = tb!
        CMTimebaseSetTime(timebase, time: .zero)
        // Rate stays 0 until start() — prevents the timebase from advancing
        // during the async gap between init and start, which would cause
        // the first batch of frames to be considered "late" and dropped.
        CMTimebaseSetRate(timebase, rate: 0.0)
        displayLayer.controlTimebase = timebase

        // Install the layers and seed the still in ONE action-free transaction, so
        // Core Animation doesn't play an implicit "onOrderIn" animation (the video
        // appearing to zoom/fade in). The still is an IOSurface-backed sample buffer
        // at PTS 0 — unlike CALayer.contents (black when hosted cross-process) it
        // composites into WallpaperAgent's CALayerHost, so the desktop shows the
        // still immediately; the video's first real frame (also PTS 0) plays over it
        // once rate=1.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.sublayers?.filter { $0.name == "keira.stillFrame" }.forEach { $0.removeFromSuperlayer() }
        rootLayer.addSublayer(displayLayer)
        rootLayer.addSublayer(stillFrameLayer)
        traceLog("  [Renderer #\(debugID)] CREATED for \(asset.url.lastPathComponent), displayLayer=\(ObjectIdentifier(displayLayer)), rootLayer sublayers=\((rootLayer.sublayers?.count ?? 0))")
        if let stillImage, let stillBuffer = makeStillSampleBuffer(from: stillImage) {
            // Tag DisplayImmediately so the still is shown the instant it's enqueued,
            // rather than waiting on the control timebase (which is frozen at rate 0 here).
            // Without this the frame can sit undisplayed → the layer reads empty → black.
            Self.setDisplayImmediately(stillBuffer)
            renderer.enqueue(stillBuffer)
            traceLog("  [Renderer #\(debugID)] Seeded still into display layer (\(stillImage.width)x\(stillImage.height))")
        } else {
            traceLog("  [Renderer #\(debugID)] No still to seed (stillImage present: \(stillImage != nil))")
        }
        CATransaction.commit()
        // flush() (not just commit()) is what pushes the layer tree to the render
        // server for a REMOTE context — without it the still never reaches the
        // WindowServer and the desktop stays black until a later flush.
        CATransaction.flush()
    }

    /// Start playback: decode and enqueue the first frame, then begin the feed loop.
    /// Runs on the renderer's serial queue rather than the caller's thread — the
    /// first-frame `copyNextSampleBuffer` is a blocking decode, and the caller is a
    /// Swift-concurrency (cooperative) task; blocking a cooperative thread violates
    /// forward progress and starves the extension's tiny executor.
    ///
    /// `completion`, if provided, receives success only AFTER a real video sample is
    /// enqueued and flushed to the render server — i.e. once this renderer's CAContext
    /// can display video. Reader creation/start failures and an empty first decode are
    /// reported explicitly instead of being mistaken for a ready black surface. The
    /// completion is called exactly once on every path, so a gated acquire never hangs.
    func start(completion: (@Sendable (Result<Void, PlaybackFailure>) -> Void)? = nil) {
        start(initialPolicy: nil, completion: completion)
    }

    func start(
        initialPolicy: (@Sendable () -> PlaybackPolicy)?,
        completion: (@Sendable (Result<Void, PlaybackFailure>) -> Void)? = nil
    ) {
        let assetName = asset.url.lastPathComponent
        let gate = CompletionGate(completion)
        Self.armDeadline(
            for: gate,
            assetName: assetName,
            operation: "decoding the first video frame"
        )
        traceLog("  [start #\(debugID)] asset=\(assetName)")
        queue.async { [weak self, assetName, gate] in
            guard let self else {
                gate.resolve(.failure(.rendererReleased(assetName)))
                return
            }
            guard !gate.isResolved else {
                failStartup(
                    .operationTimedOut(assetName, "decoding the first video frame"),
                    gate: gate
                )
                return
            }
            guard isRunning else {
                traceLog("  [start #\(debugID)] aborted — already stopped")
                gate.resolve(.failure(.stopped(assetName)))
                return
            }

            let reader: AVAssetReader
            do {
                reader = try AVAssetReader(asset: asset)
            } catch {
                failStartup(
                    .readerCreationFailed(assetName, error.localizedDescription),
                    gate: gate
                )
                return
            }
            guard !gate.isResolved else {
                failStartup(
                    .operationTimedOut(assetName, "decoding the first video frame"),
                    reader: reader,
                    gate: gate
                )
                return
            }
            let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                failStartup(.readerRejectedOutput(assetName), reader: reader, gate: gate)
                return
            }
            reader.add(output)
            guard reader.startReading() else {
                failStartup(
                    .readerStartFailed(assetName, Self.readerDiagnostic(reader)),
                    reader: reader,
                    gate: gate
                )
                return
            }
            guard !gate.isResolved else {
                failStartup(
                    .operationTimedOut(assetName, "decoding the first video frame"),
                    reader: reader,
                    gate: gate
                )
                return
            }

            // Reset timebase BEFORE first enqueue so the frame isn't seen as late.
            CMTimebaseSetTime(timebase, time: .zero)

            // Enqueue the first frame and flush it to the render server inside an
            // action-free transaction, so the context is genuinely displaying video
            // before success is reported (the deferred acquire reply gates on this).
            guard let firstSample = output.copyNextSampleBuffer() else {
                failStartup(
                    .firstFrameUnavailable(assetName, Self.readerDiagnostic(reader)),
                    reader: reader,
                    gate: gate
                )
                return
            }
            guard !gate.isResolved else {
                failStartup(
                    .operationTimedOut(assetName, "decoding the first video frame"),
                    reader: reader,
                    gate: gate
                )
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            renderer.enqueue(firstSample)
            CATransaction.commit()
            CATransaction.flush()

            currentReader = reader
            currentOutput = output
            ptsOffset = .zero
            lastEnqueuedEnd = .zero

            // Begin advancing the timebase — playback starts.
            CMTimebaseSetRate(timebase, rate: 1.0)
            // Evaluate after decode, before publishing readiness. A lock or
            // preference event may have arrived while no renderer was installed.
            if let initialPolicy { applyPolicyOnQueue(initialPolicy(), animated: false) }

            // The context now holds a real enqueued video frame — release the gate so
            // the acquire can reply and the agent can swap to us.
            guard gate.resolve(.success(())) else {
                // The deadline won while AVFoundation was blocked. Never publish a
                // late renderer as ready; discard its layers without joining our own
                // queue and leave the acquire's typed timeout as the sole result.
                failStartup(
                    .operationTimedOut(assetName, "decoding the first video frame"),
                    reader: reader,
                    gate: gate
                )
                return
            }

            prepareNextReader()
            feedFromCurrentReader()
        }
    }

    /// Shut down a renderer whose initial decode failed. This runs on the render
    /// queue, so it must not call `stop()` (which synchronously joins this queue).
    /// Removing the newly-created layers also prevents a failed opaque display layer
    /// from covering content already hosted in a reused context.
    private func failStartup(
        _ failure: PlaybackFailure,
        reader: AVAssetReader? = nil,
        gate: CompletionGate
    ) {
        extensionLog("  [start #\(debugID)] FAILED: \(failure.localizedDescription)")
        isRunning = false
        CMTimebaseSetRate(timebase, rate: 0.0)
        reader?.cancelReading()
        currentReader = nil
        currentOutput = nil
        renderer.stopRequestingMediaData()
        displayLayer.removeFromSuperlayer()
        stillFrameLayer.removeFromSuperlayer()
        gate.resolve(.failure(failure))
    }

    private static func readerDiagnostic(_ reader: AVAssetReader) -> String {
        reader.error?.localizedDescription ?? "reader status \(reader.status.rawValue)"
    }

    /// Switch to a different video IN PLACE, reusing this renderer's existing
    /// `displayLayer`. The layer is already attached to the display's CAContext and
    /// hosted by WallpaperAgent, so feeding it frames from a new asset updates the
    /// desktop — whereas building a fresh renderer (new `AVSampleBufferDisplayLayer`)
    /// added to an already-hosted context does NOT composite (the switch-between-
    /// videos bug). So we keep the one hosted layer and restart it on the new asset.
    ///
    /// Fully serialized on `queue`, no `Task`: the track load blocks the queue thread
    /// (a real thread we own, which already blocks for decodes). Because every switch
    /// runs to completion in FIFO order on one thread, rapid switching is naturally
    /// last-*requested*-wins with no cancellation bookkeeping — the only async hop is
    /// the renderer's `flush`, which is serialized and coalesces rapid switches.
    func switchVideo(
        to url: URL,
        completion: (@Sendable (Result<Void, PlaybackFailure>) -> Void)? = nil
    ) {
        let gate = CompletionGate(completion)
        Self.armDeadline(
            for: gate,
            assetName: url.lastPathComponent,
            operation: "preparing the replacement video frame"
        )
        traceLog("  [switchVideo #\(debugID)] REQUEST target=\(url.lastPathComponent)")
        queue.async { [weak self, url, gate] in
            guard let self else {
                gate.resolve(.failure(.rendererReleased(url.lastPathComponent)))
                return
            }
            guard !gate.isResolved else { return }
            guard isRunning else {
                gate.resolve(.failure(.stopped(url.lastPathComponent)))
                return
            }

            // Same verifiably-presented file, with no transition in flight: its first
            // frame was already enqueued, so this is a real (not speculative) success.
            if pendingSwitch == nil,
               !flushInFlight,
               currentReader != nil,
               lastKnownGoodAsset.url == url,
                asset.url == url {
                traceLog("  [switchVideo #\(debugID)] DEDUP: already on \(url.lastPathComponent)")
                gate.resolve(.success(()))
                return
            }

            if let superseded = pendingSwitch {
                superseded.gate.resolve(.failure(.switchSuperseded(
                    superseded.targetURL.lastPathComponent,
                    url.lastPathComponent
                )))
                pendingSwitch = nil
            }

            let newAsset = AVURLAsset(url: url)
            let track: AVAssetTrack
            switch Self.loadFirstVideoTrackBlocking(newAsset) {
            case let .success(loadedTrack):
                track = loadedTrack
            case let .failure(failure):
                extensionLog("  [switchVideo #\(debugID)] track load failed for \(url.lastPathComponent): \(failure.localizedDescription)")
                gate.resolve(.failure(failure))
                // A previous switch may already have frozen/cancelled the old reader.
                // Point the coalesced flush back at the last verified asset so it
                // resumes instead of landing on the superseded candidate.
                if flushInFlight {
                    asset = lastKnownGoodAsset
                    videoTrack = lastKnownGoodTrack
                    rollbackInProgress = true
                    restartPending = true
                }
                return
            }
            guard !gate.isResolved else {
                if flushInFlight {
                    asset = lastKnownGoodAsset
                    videoTrack = lastKnownGoodTrack
                    rollbackInProgress = true
                    restartPending = true
                }
                return
            }
            pendingSwitch = SwitchRequest(targetURL: url, gate: gate)
            rollbackInProgress = false
            asset = newAsset
            videoTrack = track
            traceLog("  [switchVideo #\(debugID)] restarting from 0 → \(url.lastPathComponent)")
            restartWithCurrentAsset()
        }
    }

    func setVideoGravity(_ gravity: AVLayerVideoGravity) {
        queue.async { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            displayLayer.videoGravity = gravity
            stillFrameLayer.contentsGravity = gravity == .resize
                ? .resize
                : gravity == .resizeAspect
                ? .resizeAspect
                : .resizeAspectFill
            CATransaction.commit()
        }
    }

    /// Tag a sample buffer so the renderer displays it immediately, replacing all
    /// previously enqueued/displayed images regardless of timestamps (per
    /// AVQueuedSampleBufferRendering docs). Used for the first frame of a switched
    /// video so the swap is instant and doesn't wait on the control timebase.
    private static func setDisplayImmediately(_ sample: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) else { return }
        let count = CFArrayGetCount(attachments)
        for i in 0 ..< count {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, i), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque(),
            )
        }
    }

    /// Load the first video track synchronously. Call ONLY from the renderer's serial
    /// `queue` — it blocks that (real, owned) thread on a semaphore while AVFoundation
    /// loads the track on its own internal queue, so there's no cooperative-executor
    /// starvation and no out-of-order Task completion. Local files load in a few ms.
    private static func loadFirstVideoTrackBlocking(
        _ asset: AVURLAsset
    ) -> Result<AVAssetTrack, PlaybackFailure> {
        let assetName = asset.url.lastPathComponent
        traceLog("  [load] blocking-load START \(assetName) (bounded to \(operationDeadline)s)")
        let load = BlockingTrackLoad()
        asset.loadTracks(withMediaType: .video) { tracks, _ in
            if let track = tracks?.first {
                load.resolve(.success(AssetTrackBox(track)))
            } else {
                load.resolve(.failure(.videoTrackUnavailable(assetName)))
            }
        }
        if load.semaphore.wait(timeout: .now() + operationDeadline) == .timedOut {
            load.resolve(.failure(.operationTimedOut(assetName, "loading the video track")))
        }
        let result = load.result ?? .failure(.operationTimedOut(assetName, "loading the video track"))
        traceLog("  [load] blocking-load DONE \(assetName) result=\(String(describing: result))")
        return result.map(\.value)
    }

    /// Stop playback. Dispatches synchronously to the renderer queue to ensure
    /// no callback is mid-flight before canceling the reader.
    func stop() {
        queue.sync {
            extensionLog("  [stop #\(debugID)] stopping renderer for \(asset.url.lastPathComponent)")
            cancelRamp()
            cancelDeepPauseTimer()
            isRunning = false
            CMTimebaseSetRate(timebase, rate: 0)
            renderer.stopRequestingMediaData()
            currentReader?.cancelReading()
            nextReader?.cancelReading()
        }
        // Clean up layers from the layer tree
        displayLayer.removeFromSuperlayer()
        stillFrameLayer.removeFromSuperlayer()
    }

    private func pause() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !isPaused else { return }
        traceLog("  [pause #\(debugID)]")
        isPaused = true
        CMTimebaseSetRate(timebase, rate: 0.0)
        generateStillFrame()
        scheduleDeepPause()
    }

    private func resume() {
        dispatchPrecondition(condition: .onQueue(queue))
        // An interrupted ramp-down still has isPaused=false. Always restore the
        // clock; otherwise cancellation can leave active playback near rate zero.
        traceLog("  [resume #\(debugID)] currentReader=\(currentReader == nil ? "nil(deep)" : "live") asset=\(asset.url.lastPathComponent) rate→1")
        isPaused = false
        cancelDeepPauseTimer()
        stillFrameLayer.opacity = 0
        if currentReader == nil {
            // Woke from deep pause — readers were freed. Recreate CONTINUING from the paused
            // position (seamless, no black) so a screen-lock/display-sleep wake resumes the
            // same video instead of restarting it.
            if recreatePlayback(seamlessResume: true) {
                CMTimebaseSetRate(timebase, rate: 1.0)
            }
        } else {
            CMTimebaseSetRate(timebase, rate: 1.0)
        }
    }

    func applyPolicy(_ policy: PlaybackPolicy, animated: Bool = false) {
        // Workspace, power and XPC callbacks arrive on different queues. Clock,
        // reader, pause and timer state must share the decoder's serial queue.
        queue.async { [weak self] in
            self?.applyPolicyOnQueue(policy, animated: animated)
        }
    }

    private func applyPolicyOnQueue(_ policy: PlaybackPolicy, animated: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isRunning else { return }
        guard policy != currentPolicy else {
            // A hard sleep/wake command supersedes an earlier animation even
            // when the policy tier is unchanged. Do not leave a partial ramp.
            if !animated {
                cancelRamp()
                if policy == .paused { pause() } else { resume() }
            }
            return
        }
        let oldPolicy = currentPolicy
        currentPolicy = policy
        extensionLog("  [applyPolicy #\(debugID)] \(oldPolicy) → \(policy) animated=\(animated) asset=\(asset.url.lastPathComponent)")
        cancelRamp()

        switch policy {
        case .paused:
            if animated {
                rampDown()
            } else {
                pause()
            }
        case .full, .reduced, .minimal:
            if animated, oldPolicy == .paused {
                rampUp()
            } else {
                resume()
            }
        }
    }

    // MARK: - Ramp (Apple-like lock screen transition)

    /// Ramp duration in seconds and step interval aligned to display refresh rate.
    /// At 120Hz (8.3ms) this gives 240 steps; at 60Hz it's 120 steps.
    private static let rampDuration: TimeInterval = 2.0
    private static let rampStepInterval: TimeInterval = 1.0 / 120.0

    /// Ease-in-out cubic: smooth acceleration then deceleration.
    /// t in [0, 1] → output in [0, 1].
    private static func easeInOut(_ t: Double) -> Double {
        t < 0.5
            ? 4.0 * t * t * t
            : 1.0 - pow(-2.0 * t + 2.0, 3) / 2.0
    }

    /// Gradually reduce timebase rate to zero, then freeze.
    /// Uses a smooth ease-in curve so the deceleration looks natural.
    private func rampDown() {
        guard !isPaused else { return }
        let totalSteps = Int(Self.rampDuration / Self.rampStepInterval)
        var step = 0
        let generation = rampGeneration

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.rampStepInterval, repeating: Self.rampStepInterval)
        timer.setEventHandler { [weak self] in
            guard let self, isRunning, rampGeneration == generation else {
                timer.cancel()
                return
            }
            step += 1
            let progress = Double(step) / Double(totalSteps)
            // Ease-in: slow start, fast finish → rate drops slowly at first
            let eased = Self.easeInOut(progress)
            let rate = max(1.0 - eased, 0.0)
            CMTimebaseSetRate(timebase, rate: rate)

            if step >= totalSteps {
                timer.cancel()
                rampTimer = nil
                isPaused = true
                generateStillFrame()
                scheduleDeepPause()
            }
        }
        rampTimer = timer
        timer.resume()
    }

    /// Gradually increase timebase rate from zero to 1.0.
    /// Uses a smooth ease-out curve so acceleration looks natural.
    private func rampUp() {
        guard isPaused else { resume(); return }
        isPaused = false
        cancelDeepPauseTimer()
        stillFrameLayer.opacity = 0

        if currentReader == nil {
            // Deep-paused: no frames to ramp into. Wake instantly (continuing from the paused
            // position, seamless) instead of running a 2-second ramp against an empty pipeline.
            if recreatePlayback(seamlessResume: true) {
                CMTimebaseSetRate(timebase, rate: 1.0)
            }
            return
        }

        let totalSteps = Int(Self.rampDuration / Self.rampStepInterval)
        var step = 0
        let generation = rampGeneration

        // Kick off immediately so there's no dead frame at rate 0
        CMTimebaseSetRate(timebase, rate: 0.01)

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.rampStepInterval, repeating: Self.rampStepInterval)
        timer.setEventHandler { [weak self] in
            guard let self, isRunning, rampGeneration == generation else {
                timer.cancel()
                return
            }
            step += 1
            let progress = Double(step) / Double(totalSteps)
            let eased = Self.easeInOut(progress)
            let rate = min(eased, 1.0)
            CMTimebaseSetRate(timebase, rate: rate)

            if step >= totalSteps {
                timer.cancel()
                rampTimer = nil
            }
        }
        rampTimer = timer
        timer.resume()
    }

    private func cancelRamp() {
        rampGeneration &+= 1
        rampTimer?.cancel()
        rampTimer = nil
    }

    // MARK: - Deep Pause

    //
    // After a sustained pause (lock screen overnight, brightness at zero, etc.)
    // the asset reader still holds decoded buffers and the underlying video
    // decoder. Tearing them down frees memory and lets the system fully idle.
    // On resume we recreate the pipeline from scratch via `recreatePlayback()`.

    private static let deepPauseDelay: TimeInterval = 30

    private func scheduleDeepPause() {
        cancelDeepPauseTimer()
        let generation = deepPauseGeneration
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.deepPauseDelay)
        timer.setEventHandler { [weak self] in
            guard let self, deepPauseGeneration == generation else { return }
            enterDeepPause()
        }
        deepPauseTimer = timer
        timer.resume()
    }

    private func cancelDeepPauseTimer() {
        deepPauseGeneration &+= 1
        deepPauseTimer?.cancel()
        deepPauseTimer = nil
    }

    /// Runs on the renderer queue when the deep-pause timer fires.
    private func enterDeepPause() {
        deepPauseTimer = nil
        guard isRunning, isPaused, currentReader != nil else { return }
        renderer.stopRequestingMediaData()
        currentReader?.cancelReading()
        nextReader?.cancelReading()
        currentReader = nil
        currentOutput = nil
        nextReader = nil
        nextOutput = nil
        extensionLog("  [Renderer] Deep-paused — freed asset readers")
    }

    /// Rebuild the playback pipeline on the renderer queue. Two modes:
    /// - `seamlessResume: true` (deep-pause wake): CONTINUE from the paused timebase
    ///   position, keeping the last frame on screen — no black flash, no restart-from-0.
    ///   This is what a screen-lock/display-sleep wake uses so the video resumes where it
    ///   left off (Kiri: "show the same video continuously", not blink-and-restart).
    /// - `seamlessResume: false` (error recovery): hard reset to time 0 while still
    ///   retaining the previous displayed image until a verified new frame arrives.
    /// Caller restores the timebase rate.
    @discardableResult
    private func recreatePlayback(seamlessResume: Bool = false) -> Bool {
        traceLog("  [recreatePlayback #\(debugID)] seamless=\(seamlessResume) asset=\(asset.url.lastPathComponent)")
        renderer.stopRequestingMediaData()
        currentReader?.cancelReading()
        nextReader?.cancelReading()
        nextReader = nil
        nextOutput = nil

        let resumeTime = CMTimebaseGetTime(timebase)
        let continuing = seamlessResume && resumeTime.isNumeric && resumeTime > .zero
        // Never clear the last displayed image before a replacement frame is known
        // good. Error recovery used to expose an empty opaque layer here, turning a
        // recoverable decode fault into a permanent black wallpaper.
        renderer.flush(removingDisplayedImage: false)

        let assetName = asset.url.lastPathComponent
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            terminalRecoveryFailure(.readerCreationFailed(assetName, error.localizedDescription))
            return false
        }
        if continuing {
            // Resume reading from the paused position (AVAssetReader seeks to the enclosing
            // keyframe and emits from here) so playback continues instead of restarting.
            reader.timeRange = CMTimeRange(start: resumeTime, duration: .positiveInfinity)
        }
        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            terminalRecoveryFailure(.readerRejectedOutput(assetName), reader: reader)
            return false
        }
        reader.add(output)
        guard reader.startReading() else {
            terminalRecoveryFailure(
                .readerStartFailed(assetName, Self.readerDiagnostic(reader)),
                reader: reader
            )
            return false
        }

        ptsOffset = .zero
        lastEnqueuedEnd = continuing ? resumeTime : .zero
        if !continuing {
            CMTimebaseSetTime(timebase, time: .zero)
        }

        // Enqueue the first frame tagged DisplayImmediately so it replaces the held frame the
        // instant it decodes — seamless when continuing, and no wait-on-timebase on reset.
        guard let first = output.copyNextSampleBuffer() else {
            terminalRecoveryFailure(
                .firstFrameUnavailable(assetName, Self.readerDiagnostic(reader)),
                reader: reader
            )
            return false
        }
        Self.setDisplayImmediately(first)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.enqueue(first)
        CATransaction.commit()
        CATransaction.flush()
        let pts = CMSampleBufferGetPresentationTimeStamp(first)
        let dur = CMSampleBufferGetDuration(first)
        if pts.isValid {
            lastEnqueuedEnd = dur.isValid && dur > .zero
                ? CMTimeAdd(pts, dur)
                : CMTimeAdd(pts, CMTime(value: 1, timescale: 60))
        }

        currentReader = reader
        currentOutput = output

        prepareNextReader()
        feedFromCurrentReader()
        return true
    }

    /// Terminal recovery failure handling runs on `queue`; it therefore performs
    /// local cleanup directly and never calls `stop()` (which synchronously joins
    /// this queue). The last displayed image stays held while state revokes readiness
    /// and permits a subsequent acquire to install a replacement renderer.
    private func terminalRecoveryFailure(
        _ failure: PlaybackFailure,
        reader: AVAssetReader? = nil
    ) {
        extensionLog("  [recreatePlayback #\(debugID)] TERMINAL: \(failure.localizedDescription)")
        isRunning = false
        CMTimebaseSetRate(timebase, rate: 0.0)
        renderer.stopRequestingMediaData()
        reader?.cancelReading()
        currentReader?.cancelReading()
        nextReader?.cancelReading()
        currentReader = nil
        currentOutput = nil
        nextReader = nil
        nextOutput = nil
        WallpaperState.shared.markRendererUnready(self)
    }

    /// Restart playback on the already-set `asset`/`videoTrack` from time 0 — the
    /// video changed, so there's no timeline to preserve (that's only for gapless
    /// looping of the SAME clip). This is `start()`'s sequence applied to a live
    /// renderer: freeze the clock (rate 0) so the fresh PTS-0 frames aren't judged
    /// "late", async-flush the decoder (a `flush` is a decoder RESET and discards
    /// anything enqueued before it completes — that was the "no reaction" bug), then
    /// in the completion reset the timeline to 0, enqueue the first IDR frame, and
    /// resume at rate 1. `removingDisplayedImage:false` holds the last frame (no
    /// black) until that first frame lands. Must run on `queue`.
    private func restartWithCurrentAsset() {
        // Serialize the decoder reset: if a flush is already in flight, just mark that
        // a restart is wanted. When that flush completes it will restart to whatever
        // `asset` is by then (the latest pick) — so rapid switching coalesces to one
        // reset per settle, never two overlapping flushes.
        traceLog("  [restart #\(debugID)] ENTER flushInFlight=\(flushInFlight) restartPending=\(restartPending) asset=\(asset.url.lastPathComponent)")
        if flushInFlight {
            restartPending = true
            traceLog("  [restart #\(debugID)] flush in flight → coalescing to latest (\(asset.url.lastPathComponent))")
            return
        }
        flushInFlight = true
        // Freeze the clock up front so it can't advance past PTS 0 during the async
        // flush — otherwise the first frames arrive "late" and get dropped.
        CMTimebaseSetRate(timebase, rate: 0.0)
        renderer.stopRequestingMediaData()
        currentReader?.cancelReading()
        nextReader?.cancelReading()
        nextReader = nil
        nextOutput = nil

        traceLog("  [restart #\(debugID)] flushing decoder for \(asset.url.lastPathComponent)")
        // Keep the currently displayed frame (no blank) — the first new frame below is
        // tagged DisplayImmediately, which replaces it the instant it decodes.
        renderer.flush(removingDisplayedImage: false) { [weak self] in
            guard let self else { extensionLog("  [restart] FLUSH-CB but self gone (flushInFlight leaks!)"); return }
            traceLog("  [restart #\(debugID)] FLUSH-CB fired (rendererStatus=\(renderer.status.rawValue)) → hop to queue")
            queue.async { [weak self] in
                guard let self else { return }
                flushInFlight = false
                traceLog("  [restart #\(debugID)] FLUSH-CB on queue: flushInFlight→false, restartPending=\(restartPending), asset=\(asset.url.lastPathComponent), isRunning=\(isRunning)")
                // A deadline may have fired while AVFoundation owned the queue or
                // while the async decoder flush was outstanding. Roll back without
                // ever allowing that late candidate to become last-known-good.
                if abandonExpiredSwitch() { return }
                // Switches arrived during the flush → do exactly one more restart to
                // the newest asset, instead of feeding this (now stale) one.
                if restartPending {
                    restartPending = false
                    traceLog("  [restart #\(debugID)] coalesced → restarting to \(asset.url.lastPathComponent)")
                    restartWithCurrentAsset()
                    return
                }
                guard isRunning else {
                    if let request = pendingSwitch {
                        pendingSwitch = nil
                        request.gate.resolve(.failure(.stopped(request.targetURL.lastPathComponent)))
                    }
                    return
                }
                let assetName = asset.url.lastPathComponent
                let reader: AVAssetReader
                do {
                    reader = try AVAssetReader(asset: asset)
                } catch {
                    failCurrentSwitch(
                        .readerCreationFailed(assetName, error.localizedDescription)
                    )
                    return
                }
                if abandonExpiredSwitch(reader: reader) { return }
                let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else {
                    failCurrentSwitch(.readerRejectedOutput(assetName), reader: reader)
                    return
                }
                reader.add(output)
                guard reader.startReading() else {
                    failCurrentSwitch(
                        .readerStartFailed(assetName, Self.readerDiagnostic(reader)),
                        reader: reader
                    )
                    return
                }
                if abandonExpiredSwitch(reader: reader) { return }
                currentReader = reader
                currentOutput = output

                // Fresh timeline from 0.
                ptsOffset = .zero
                lastEnqueuedEnd = .zero
                CMTimebaseSetTime(timebase, time: .zero)

                // Enqueue the first (IDR) frame while the clock is still frozen, exactly
                // like start(), so it isn't dropped as late. Tag it DisplayImmediately so
                // it replaces the retained old frame the moment it decodes — an instant,
                // blank-free swap that doesn't depend on the timebase (important since a
                // switch can land while paused, rate=0).
                guard let first = output.copyNextSampleBuffer() else {
                    failCurrentSwitch(
                        .firstFrameUnavailable(assetName, Self.readerDiagnostic(reader)),
                        reader: reader
                    )
                    return
                }
                if abandonExpiredSwitch(reader: reader) { return }
                Self.setDisplayImmediately(first)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                renderer.enqueue(first)
                CATransaction.commit()
                CATransaction.flush()
                let pts = CMSampleBufferGetPresentationTimeStamp(first)
                let dur = CMSampleBufferGetDuration(first)
                if pts.isValid {
                    lastEnqueuedEnd = dur.isValid && dur > .zero
                        ? CMTimeAdd(pts, dur)
                        : CMTimeAdd(pts, CMTime(value: 1, timescale: 60))
                }

                let completedSwitch = pendingSwitch
                if let completedSwitch {
                    // Resolve only after the first replacement sample is enqueued and
                    // flushed. If the deadline won the final race, roll back and do not
                    // let its callback publish the new wallpaper ID.
                    guard completedSwitch.gate.resolve(.success(())) else {
                        _ = abandonExpiredSwitch(reader: reader)
                        return
                    }
                    pendingSwitch = nil
                }
                CMTimebaseSetRate(timebase, rate: isPaused ? 0.0 : 1.0)
                traceLog("  [restart #\(debugID)] playing \(asset.url.lastPathComponent) rate=\(isPaused ? 0 : 1) rendererStatus=\(renderer.status.rawValue) requiresFlush=\(renderer.requiresFlushToResumeDecoding) readerStatus=\(reader.status.rawValue) err=\(renderer.error?.localizedDescription ?? "-")")
                lastKnownGoodAsset = asset
                lastKnownGoodTrack = videoTrack
                rollbackInProgress = false
                feedLogBudget = 4
                prepareNextReader()
                feedFromCurrentReader()
            }
        }
    }

    /// Fail the pending verified switch and restore the last asset known to have
    /// enqueued a frame. The renderer flush retains that displayed frame, so failed
    /// media never replaces it with black while the rollback reader is prepared.
    private func failCurrentSwitch(
        _ failure: PlaybackFailure,
        reader: AVAssetReader? = nil
    ) {
        extensionLog("  [switchVideo #\(debugID)] FAILED: \(failure.localizedDescription)")
        reader?.cancelReading()
        currentReader = nil
        currentOutput = nil

        if let request = pendingSwitch {
            pendingSwitch = nil
            request.gate.resolve(.failure(failure))
            asset = lastKnownGoodAsset
            videoTrack = lastKnownGoodTrack
            rollbackInProgress = true
            traceLog("  [switchVideo #\(debugID)] rolling back to \(asset.url.lastPathComponent)")
            restartWithCurrentAsset()
        } else if rollbackInProgress {
            // Do not retry forever if the previously-good file disappeared or its
            // decoder also became unavailable. Its last displayed frame remains held.
            rollbackInProgress = false
            CMTimebaseSetRate(timebase, rate: 0.0)
            extensionLog("  [switchVideo #\(debugID)] rollback also failed; retaining the last displayed frame")
        } else {
            CMTimebaseSetRate(timebase, rate: 0.0)
        }
    }

    /// A switch deadline is resolved by `deadlineQueue`, which remains responsive
    /// even if AVFoundation is blocking `queue`. Once the worker returns here, cancel
    /// its late reader and restore the last verified asset without synchronously
    /// calling `stop()` on this same queue.
    @discardableResult
    private func abandonExpiredSwitch(reader: AVAssetReader? = nil) -> Bool {
        guard let request = pendingSwitch, request.gate.isResolved else { return false }
        extensionLog("  [switchVideo #\(debugID)] abandoning late work for \(request.targetURL.lastPathComponent)")
        reader?.cancelReading()
        currentReader = nil
        currentOutput = nil
        pendingSwitch = nil
        restartPending = false
        asset = lastKnownGoodAsset
        videoTrack = lastKnownGoodTrack
        rollbackInProgress = true
        restartWithCurrentAsset()
        return true
    }

    // MARK: - Preloaded Loop Reader

    private func prepareNextReader() {
        // Deferred to a separate queue job so the (brief, blocking) variant track load
        // doesn't stall whatever called us — but still strictly ordered on `queue`,
        // no Task.
        queue.async { [weak self] in
            guard let self, isRunning else { return }
            let nextURL = variantSelector?()
            if let nextURL, nextURL != asset.url {
                let newAsset = AVURLAsset(url: nextURL)
                guard case let .success(track) = Self.loadFirstVideoTrackBlocking(newAsset) else {
                    traceLog("  [Renderer] Could not load video track in variant: \(nextURL.lastPathComponent)")
                    return
                }
                installNextReader(asset: newAsset, track: track)
            } else {
                installNextReader(asset: asset, track: videoTrack)
            }
        }
    }

    /// Build an asset reader on the renderer queue and store it as the
    /// preloaded next reader. Must run on `queue`.
    private func installNextReader(asset: AVURLAsset, track: AVAssetTrack) {
        guard let reader = try? AVAssetReader(asset: asset) else {
            traceLog("  [Renderer] Failed to create next reader")
            return
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        nextReader = reader
        nextOutput = output
    }

    /// Swap to the preloaded next reader at a loop boundary.
    /// Uses timing offset for gapless continuation — no flush, no timebase reset.
    private func swapToNextReader(exhaustedReaderID: ObjectIdentifier) {
        // A stop, deep pause, or recovery can run between exhaustion and this
        // queued continuation. Never advance a released or replaced reader.
        guard isRunning, let currentReader,
              ObjectIdentifier(currentReader) == exhaustedReaderID else { return }
        renderer.stopRequestingMediaData()

        // Advance offset so the next loop's DTS/PTS continue the timeline.
        ptsOffset = lastEnqueuedEnd

        if let nr = nextReader, let no = nextOutput {
            if let nrAsset = nr.asset as? AVURLAsset, nrAsset.url != asset.url {
                asset = nrAsset
                videoTrack = no.track
                traceLog("  [Renderer] Switched variant: \(nrAsset.url.lastPathComponent)")
            }
            self.currentReader = nr
            currentOutput = no
            nextReader = nil
            nextOutput = nil
        } else {
            traceLog("  [Renderer] Next reader not ready, creating synchronously")
            guard let reader = try? AVAssetReader(asset: asset) else {
                traceLog("  [Renderer] Failed to create fallback reader")
                return
            }
            let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            reader.add(output)
            self.currentReader = reader
            currentOutput = output
        }

        self.currentReader?.startReading()

        prepareNextReader()
        feedFromCurrentReader()
    }

    // MARK: - Playback Loop

    private func feedFromCurrentReader() {
        guard isRunning, let currentReader else { return }
        let readerID = ObjectIdentifier(currentReader)
        renderer.requestMediaDataWhenReady(on: queue) { [weak self] in
            guard let self, isRunning, let currentReader = self.currentReader,
                  ObjectIdentifier(currentReader) == readerID else { return }

            // Unrecoverable failure — full reset.
            // Dispatch async: requestMediaDataWhenReady is not reentrant.
            if renderer.status == .failed {
                extensionLog("  [Renderer] Status failed: \(renderer.error?.localizedDescription ?? "unknown"), recovering")
                renderer.stopRequestingMediaData()
                queue.async { [weak self] in
                    guard let self, isRunning, let currentReader = self.currentReader,
                          ObjectIdentifier(currentReader) == readerID else { return }
                    recoverFromError()
                }
                return
            }

            // Decoder hit a discontinuity or error — flush and continue feeding.
            if renderer.requiresFlushToResumeDecoding {
                traceLog("  [feed #\(debugID)] requiresFlushToResumeDecoding=YES → renderer.flush() (frames enqueued after may be discarded); status=\(renderer.status.rawValue)")
                renderer.flush(removingDisplayedImage: false)
            }

            var enqueuedThisTick = 0
            while renderer.isReadyForMoreMediaData {
                if let sample = currentOutput?.copyNextSampleBuffer() {
                    let adjusted = offsetTimingForLoop(sample)
                    enqueuedThisTick += 1

                    // Track the highest end time (max handles B-frame reordering).
                    // Some containers emit padding samples with invalid PTS — skip those
                    // to prevent NaN from poisoning the timeline offset.
                    let pts = CMSampleBufferGetPresentationTimeStamp(adjusted)
                    let dur = CMSampleBufferGetDuration(adjusted)
                    if pts.isValid {
                        let sampleEnd = dur.isValid && dur > .zero
                            ? CMTimeAdd(pts, dur)
                            : CMTimeAdd(pts, CMTime(value: 1, timescale: 60))
                        if sampleEnd > lastEnqueuedEnd {
                            lastEnqueuedEnd = sampleEnd
                        }
                    }

                    renderer.enqueue(adjusted)
                } else {
                    // Dispatch async: requestMediaDataWhenReady is not reentrant.
                    if feedLogBudget > 0 {
                        traceLog("  [feed #\(debugID)] reader exhausted after enqueuing this tick=\(enqueuedThisTick); status=\(renderer.status.rawValue) → swapToNextReader")
                    }
                    renderer.stopRequestingMediaData()
                    queue.async { [weak self] in
                        self?.swapToNextReader(exhaustedReaderID: readerID)
                    }
                    return
                }
            }
            if feedLogBudget > 0 {
                feedLogBudget -= 1
                traceLog("  [feed #\(debugID)] tick enqueued=\(enqueuedThisTick) status=\(renderer.status.rawValue) requiresFlush=\(renderer.requiresFlushToResumeDecoding) ready=\(renderer.isReadyForMoreMediaData) timebase=\(CMTimebaseGetTime(timebase).seconds)")
            }
        }
    }

    /// Offset both DTS and PTS of a sample for gapless looping.
    /// Returns the original sample unchanged for the first loop (no copy needed).
    /// For subsequent loops, creates a lightweight copy with adjusted timing
    /// (shares the underlying data buffer — only the timing metadata differs).
    private func offsetTimingForLoop(_ sample: CMSampleBuffer) -> CMSampleBuffer {
        guard ptsOffset > .zero else { return sample }

        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let dts = CMSampleBufferGetDecodeTimeStamp(sample)
        let dur = CMSampleBufferGetDuration(sample)

        var timingInfo = CMSampleTimingInfo(
            duration: dur,
            presentationTimeStamp: pts.isValid ? CMTimeAdd(pts, ptsOffset) : pts,
            decodeTimeStamp: dts.isValid ? CMTimeAdd(dts, ptsOffset) : .invalid,
        )

        var adjusted: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: nil,
            sampleBuffer: sample,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timingInfo,
            sampleBufferOut: &adjusted,
        )

        return adjusted ?? sample
    }

    /// Reset everything and restart playback from scratch after a decoder error.
    private func recoverFromError() {
        if recreatePlayback() {
            CMTimebaseSetRate(timebase, rate: isPaused ? 0.0 : 1.0)
        }
    }

    // MARK: - Still Frame

    private func generateStillFrame() {
        // DISABLED. This spawned an AVAssetImageGenerator (its own video decoder) on
        // every pause to set stillFrameLayer.contents — but a CALayer.contents CGImage
        // does NOT composite in a remote CAContext (RE-confirmed), so it never showed
        // anything. Meanwhile, when the desktop thrashes idle/default, these generators
        // pile up and compete with the playback reader for the appex's limited video-
        // decoder resources, stalling playback (the ~20s "starvation"). When paused the
        // displayLayer already holds the last frame, so nothing visible is lost.
        traceLog("  [generateStillFrame #\(debugID)] skipped (no-op still; last frame held by displayLayer)")
    }

    #if KEIRA_RENDERER_TESTS
    /// Barrier for the hermetic AVFoundation regression harness. Not shipped.
    func completePendingCommands(_ completion: @escaping @Sendable () -> Void) {
        queue.async(execute: completion)
    }

    /// Capture the actual EOF continuation for deterministic teardown coverage.
    /// The harness decides when it runs, modelling an already queued callback.
    func captureLoopContinuation(_ completion: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void) {
        queue.async { [self] in
            guard let currentReader else { preconditionFailure("Expected a live test reader") }
            let readerID = ObjectIdentifier(currentReader)
            completion { [self] in
                queue.async { [self] in swapToNextReader(exhaustedReaderID: readerID) }
            }
        }
    }
    #endif
}
