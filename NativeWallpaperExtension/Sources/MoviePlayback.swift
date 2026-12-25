// SPDX-License-Identifier: MIT
@preconcurrency import AVFoundation
import QuartzCore

/// One muted, video-only timeline per hosted surface. AVFoundation supplies
/// decoded frames on demand. Each loop continues the same clock, including
/// when a pause straddles the end of a clip.
final class MoviePlayback: @unchecked Sendable {
    enum Failure: Error { case noTrack, badClock, badFrame, stopped }
    @MainActor let layer: AVSampleBufferDisplayLayer
    private let sink: AVSampleBufferVideoRenderer
    let timebase: CMTimebase
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let trackStart: CMTime
    private let duration: CMTime
    private let pixelFormat: OSType
    private let pauseDelay: DispatchTimeInterval
    private let queue = DispatchQueue(label: "com.keiraengine.keira.movie")
    // From start until shutdown, only queue accesses these fields.
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var origin = CMTime.invalid
    private var offset = CMTime.zero
    private var lastTime = CMTime.invalid
    private var policy = PlaybackPolicy.paused
    private var ramp: DispatchSourceTimer?
    private var releaseTimer: DispatchSourceTimer?
    private var stopped = false
    private var failure: (@Sendable () -> Void)?
    private var generation = 0

    @MainActor init(url: URL, pauseDelay: DispatchTimeInterval = .seconds(30)) async throws {
        self.pauseDelay = pauseDelay
        guard url.isFileURL else { throw Failure.noTrack }
        let movie = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        guard let video = try await movie.loadTracks(withMediaType: .video).first else { throw Failure.noTrack }
        let range = try await video.load(.timeRange)
        let size = try await video.load(.naturalSize)
        guard range.start.isNumeric, range.duration.isNumeric, range.duration > .zero,
              size.width > 0, size.height > 0, size.width <= 16_384, size.height <= 16_384,
              size.width * size.height <= 67_108_864 else { throw Failure.noTrack }
        // Keep high-bit-depth sources in 10-bit YUV through the display layer.
        // HDR tracks may signal the transfer function without a component depth.
        let formats = try await video.load(.formatDescriptions)
        let highPrecision = formats.contains { description in
            let depth = CMFormatDescriptionGetExtension(description,
                extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber
            return (depth?.intValue ?? 8) > 8
        }
        let hdrTracks = try await movie.loadTracks(withMediaCharacteristic: .containsHDRVideo)
        pixelFormat = highPrecision || hdrTracks.contains(where: { $0.trackID == video.trackID })
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var clock: CMTimebase?
        guard CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(),
                                             timebaseOut: &clock) == noErr, let clock else { throw Failure.badClock }
        asset = movie
        track = video
        trackStart = range.start
        duration = range.duration
        timebase = clock
        let display = AVSampleBufferDisplayLayer()
        display.controlTimebase = clock
        layer = display
        sink = display.sampleBufferRenderer
        CMTimebaseSetTime(clock, time: .zero)
    }

    var positionInLoop: CMTime {
        let time = CMTimebaseGetTime(timebase).seconds
        guard time.isFinite, time > 0 else { return .zero }
        return CMTime(seconds: time.truncatingRemainder(dividingBy: duration.seconds), preferredTimescale: 60_000)
    }

    func start(initialPolicy: @escaping @Sendable () -> PlaybackPolicy = { .full },
               onFailure: @escaping @Sendable () -> Void = {},
               completion: @escaping @Sendable (Result<Void, Failure>) -> Void) {
        queue.async { [self] in
            guard !stopped, reader == nil, failure == nil else { completion(.failure(.stopped)); return }
            do {
                try openLoop()
                try enqueueNext()
                failure = onFailure
                change(initialPolicy(), animated: false)
                completion(.success(()))
            } catch {
                shutdown()
                completion(.failure(.badFrame))
            }
        }
    }

    private func openLoop(at elapsed: CMTime = .zero) throws {
        let next = try AVAssetReader(asset: asset)
        if elapsed > .zero {
            next.timeRange = CMTimeRange(start: trackStart + elapsed, duration: duration - elapsed)
        }
        let frames = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        frames.alwaysCopiesSampleData = false
        guard next.canAdd(frames) else { throw Failure.noTrack }
        next.add(frames)
        guard next.startReading() else { throw Failure.badFrame }
        reader = next
        output = frames
        // A seek is still part of the current loop. Retain its original epoch.
        origin = elapsed > .zero ? trackStart : .invalid
    }

    private func enqueueNext() throws {
        var frame = output?.copyNextSampleBuffer()
        if frame == nil, reader?.status == .completed, origin.isNumeric {
            offset = lastTime.isNumeric
                ? CMTimeMaximum(offset + duration, lastTime + CMTime(value: 1, timescale: 600))
                : offset + duration
            try openLoop()
            frame = output?.copyNextSampleBuffer()
        }
        guard let frame, frame.isValid, frame.imageBuffer != nil, frame.presentationTimeStamp.isNumeric
        else { throw Failure.badFrame }
        if !origin.isNumeric { origin = frame.presentationTimeStamp }
        let position = offset + (frame.presentationTimeStamp - origin)
        if policy == .minimal || policy == .reduced {
            let interval = CMTime(value: 1, timescale: policy == .minimal ? 15 : 30)
            if lastTime.isNumeric, position - lastTime < interval { return }
        }
        var timing = CMSampleTimingInfo(duration: frame.duration, presentationTimeStamp: position, decodeTimeStamp: .invalid)
        var adjusted: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: frame, sampleTimingEntryCount: 1,
                                                    sampleTimingArray: &timing, sampleBufferOut: &adjusted) == noErr,
              let adjusted else { throw Failure.badFrame }
        if !lastTime.isNumeric {
            adjusted.sampleAttachments[0][.displayImmediately] = true
            #if KEIRA_RENDERER_TESTS
            if let image = frame.imageBuffer {
                preparedFrame = (frame.presentationTimeStamp, position, CVPixelBufferGetPixelFormatType(image))
            }
            #endif
        }
        sink.enqueue(adjusted)
        guard sink.status != .failed else { throw Failure.badFrame }
        lastTime = position
    }

    private func supply(_ ticket: Int) {
        guard ticket == generation, !stopped, policy != .paused else { return }
        do {
            // Bound each turn so even malformed timestamps cannot starve stop.
            for _ in 0..<8 {
                guard sink.isReadyForMoreMediaData else { return }
                try enqueueNext()
            }
            queue.async { [weak self] in self?.supply(ticket) }
        } catch {
            let notify = failure
            shutdown()
            notify?()
        }
    }

    func applyPolicy(_ target: PlaybackPolicy, animated: Bool = false) {
        queue.async { [self] in change(target, animated: animated) }
    }

    private func change(_ target: PlaybackPolicy, animated: Bool) {
        guard !stopped, failure != nil else { return }
        if target == .paused, releaseTimer != nil || reader == nil { return }
        releaseTimer?.cancel()
        releaseTimer = nil
        generation &+= 1
        let ticket = generation
        ramp?.cancel()
        ramp = nil
        sink.stopRequestingMediaData()
        // A display sleep can invalidate AVFoundation's presentation queue.
        // Keep the last frame on screen while rebuilding a fresh timeline.
        if target != .paused && (reader == nil || sink.requiresFlushToResumeDecoding || sink.status == .failed) {
            guard restartTimeline() else { return }
        }
        if target == .paused && animated && policy != .paused {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let start = CACurrentMediaTime()
            let speed = CMTimebaseGetRate(timebase)
            timer.schedule(deadline: .now(), repeating: .milliseconds(16))
            timer.setEventHandler { [weak self] in
                guard let self, generation == ticket else { return }
                let fraction = max(0, 1 - (CACurrentMediaTime() - start) / 0.35)
                if fraction == 0 { change(.paused, animated: false) }
                else { CMTimebaseSetRate(timebase, rate: speed * fraction * fraction) }
            }
            ramp = timer
            timer.resume()
        } else {
            policy = target
            CMTimebaseSetRate(timebase, rate: target == .paused ? 0 : 1)
        }
        if policy != .paused {
            sink.requestMediaDataWhenReady(on: queue) { [weak self] in self?.supply(ticket) }
        } else {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + pauseDelay)
            timer.setEventHandler { [weak self] in self?.releasePausedReader(ticket) }
            releaseTimer = timer
            timer.resume()
        }
    }

    private func releasePausedReader(_ ticket: Int) {
        guard !stopped, generation == ticket, policy == .paused else { return }
        releaseTimer?.cancel()
        releaseTimer = nil
        reader?.cancelReading()
        reader = nil
        output = nil
        // Drop queued future frames, keeping the visible one and paused clock.
        sink.flush(removingDisplayedImage: false, completionHandler: nil)
    }

    private func restartTimeline() -> Bool {
        CMTimebaseSetRate(timebase, rate: 0)
        sink.flush()
        reader?.cancelReading()
        let now = CMTimebaseGetTime(timebase)
        let elapsed = positionInLoop
        offset = now - elapsed
        lastTime = .invalid
        do {
            try openLoop(at: elapsed)
            try enqueueNext()
            return true
        } catch {
            let notify = failure
            shutdown()
            notify?()
            return false
        }
    }

    func stop() { queue.async { [self] in shutdown() } }

    private func shutdown() {
        guard !stopped else { return }
        stopped = true
        generation &+= 1
        ramp?.cancel()
        ramp = nil
        releaseTimer?.cancel()
        releaseTimer = nil
        failure = nil
        CMTimebaseSetRate(timebase, rate: 0)
        sink.stopRequestingMediaData()
        reader?.cancelReading()
        reader = nil
        output = nil
    }

    #if KEIRA_RENDERER_TESTS
    func completePendingCommands(_ done: @escaping @Sendable () -> Void) { queue.async(execute: done) }
    func captureLoopContinuation(_ done: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void) {
        queue.async { [self] in
            let ticket = generation
            done { [weak self] in self?.queue.async { [weak self] in self?.supply(ticket) } }
        }
    }
    func simulateDecoderReset() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !stopped else { continuation.resume(returning: false); return }
                sink.stopRequestingMediaData()
                let started = restartTimeline()
                change(policy, animated: false)
                continuation.resume(returning: started)
            }
        }
    }

    private var preparedFrame: (CMTime, CMTime, OSType)?
    func firstDecodedFrame() async -> (source: CMTime, presentation: CMTime, format: OSType)? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: preparedFrame) }
        }
    }

    func readerReleased() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: reader == nil && output == nil) }
        }
    }

    func loopOffset() async -> CMTime {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: offset) } }
    }
    #endif
}
