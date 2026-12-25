import AVFoundation
import QuartzCore
import os

// Isolate the real renderer from process-wide preferences, IORegistry and the
// user's library. This harness decodes only its own generated temporary movie.
@main struct VideoRendererTests {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("fixture.mov")
        try await MovieFixture.makeMovie(at: movie)
        try await testFirstFramePolicy(movie: movie)
        try await testSustainedPause(movie: movie)
        let root = CALayer()
        WallpaperSurfaceGeometry.update(root, size: CGSize(width: 96, height: 64), scale: 1)
        let renderer = try await MoviePlayback(url: movie)
        defer { renderer.stop() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            renderer.start { result in continuation.resume(with: result.mapError { $0 as any Error }) }
        }

        // Advance the real clock across a loop without waiting out the movie.
        CMTimebaseSetRate(renderer.timebase, rate: 8)
        let deadline = ContinuousClock.now + .seconds(5)
        while await renderer.loopOffset() == .zero {
            precondition(ContinuousClock.now < deadline, "Playback never advanced through EOF")
            await Task.yield()
        }

        let reset = await renderer.simulateDecoderReset()
        precondition(reset && CMTimebaseGetRate(renderer.timebase) == 1)

        // Reproduce an interrupted ramp-down: policy says paused, but the
        // renderer has not reached isPaused=true yet and its clock is near zero.
        renderer.applyPolicy(.paused, animated: true)
        await drain(renderer)
        CMTimebaseSetRate(renderer.timebase, rate: 0.001)
        renderer.applyPolicy(.reduced)
        await drain(renderer)
        precondition(CMTimebaseGetRate(renderer.timebase) == 1, "Interrupted ramp froze active playback")

        renderer.applyPolicy(.paused, animated: true)
        await drain(renderer)
        CMTimebaseSetRate(renderer.timebase, rate: 0.3)
        renderer.applyPolicy(.paused)
        await drain(renderer)
        precondition(CMTimebaseGetRate(renderer.timebase) == 0, "Hard sleep did not supersede a pending pause animation")

        // Workspace, XPC, and power updates arrive on different queues. The final
        // active command must win after all preceding submissions have returned.
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            renderer.applyPolicy(index.isMultiple(of: 2) ? .paused : .reduced)
        }
        renderer.applyPolicy(.reduced)
        await drain(renderer)
        precondition(CMTimebaseGetRate(renderer.timebase) == 1)
        renderer.applyPolicy(.paused)
        await drain(renderer)
        precondition(CMTimebaseGetRate(renderer.timebase) == 0)
        let pendingLoop: @Sendable () -> Void = await withCheckedContinuation { continuation in
            renderer.captureLoopContinuation { continuation.resume(returning: $0) }
        }
        renderer.stop()
        // An EOF callback already queued before teardown must not restart a
        // cancelled AVAssetReader or mutate the released playback pipeline.
        pendingLoop()
        renderer.applyPolicy(.full)
        await drain(renderer)
        precondition(CMTimebaseGetRate(renderer.timebase) == 0, "Released renderer restarted")
        print("VideoRendererTests passed")
    }

    static func testSustainedPause(movie: URL) async throws {
        let renderer = try await MoviePlayback(url: movie, pauseDelay: .milliseconds(75))
        defer { renderer.stop() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            renderer.start(initialPolicy: { .paused }) { result in
                continuation.resume(with: result.mapError { $0 as any Error })
            }
        }
        // The two-second fixture has already looped. The reader must seek to
        // 1.2 seconds while the display clock continues from 3.2 seconds.
        let position = CMTime(value: 96, timescale: 30)
        CMTimebaseSetTime(renderer.timebase, time: position)
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await renderer.readerReleased()) {
            precondition(ContinuousClock.now < deadline, "Sustained pause kept the decoder open")
            try await Task.sleep(for: .milliseconds(20))
        }
        renderer.applyPolicy(.paused)
        await drain(renderer)
        precondition(CMTimebaseGetRate(renderer.timebase) == 0)
        precondition(CMTimebaseGetTime(renderer.timebase) == position)
        renderer.applyPolicy(.full)
        await drain(renderer)
        guard let first = await renderer.firstDecodedFrame() else { preconditionFailure("No frame after seeking") }
        precondition(abs(first.source.seconds - 1.2) < 1.0 / 30)
        precondition(abs(first.presentation.seconds - 3.2) < 1.0 / 30)
        precondition(first.format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        precondition(CMTimebaseGetRate(renderer.timebase) == 1)

        // A pending release must never tear down a resumed decoder.
        renderer.applyPolicy(.paused)
        renderer.applyPolicy(.full)
        try await Task.sleep(for: .milliseconds(150))
        let released = await renderer.readerReleased()
        precondition(!released && CMTimebaseGetRate(renderer.timebase) == 1)
    }

    static func testFirstFramePolicy(movie: URL) async throws {
        struct Request { let presentationMode = "locked"; let activityState = "suspended" }
        for iteration in 0..<12 {
            let manuallyPaused = iteration.isMultiple(of: 2)
            let context = OSAllocatedUnfairLock(initialState: WallpaperPlaybackContext())
            let root = CALayer()
            WallpaperSurfaceGeometry.update(root, size: CGSize(width: 96, height: 64), scale: 1)
            let renderer = try await MoviePlayback(url: movie)
            defer { renderer.stop() }
            // The renderer was created while desktop state was stale. A cold
            // locked acquire supplies the state before first-frame readiness;
            // no distributed lock notification or subsequent UPDATE is sent.
            context.withLock { $0.apply(WallpaperPresentationRequest(Request()), previousMode: "default", isPreview: false) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                renderer.start(initialPolicy: {
                    let state = context.withLock { $0 }
                    return MotionPreferences(userPaused: manuallyPaused, alwaysPauseDesktop: true,
                        pauseWhenOccluded: true, desktopOccluded: true).policy(for: 0, context: state, power: .init())
                }) { result in
                    if case .success = result {
                        precondition(CMTimebaseGetRate(renderer.timebase) == (manuallyPaused ? 0 : 1),
                                     "Acquire readiness was published before the startup policy applied")
                    }
                    continuation.resume(with: result.mapError { $0 as any Error })
                }
            }
            renderer.applyPolicy(.full)
            await drain(renderer)
            precondition(CMTimebaseGetRate(renderer.timebase) == 1)
        }
    }

    static func drain(_ renderer: MoviePlayback) async {
        await withCheckedContinuation { continuation in
            renderer.completePendingCommands { continuation.resume() }
        }
    }
}
