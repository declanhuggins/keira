import AVFoundation
import QuartzCore
import os

// Isolate the real renderer from process-wide preferences, IORegistry and the
// user's library. This harness decodes only its own generated temporary movie.
final class WallpaperState: Sendable {
    static let shared = WallpaperState()
    func markRendererUnready(_ renderer: VideoRenderer) {}
}
enum PowerMonitor {
    struct PowerState {
        var thermalState: ProcessInfo.ThermalState = .nominal
        var isOnBattery = false
        var batteryLevel = 100
        var isGameModeActive = false
        var displayBrightness: Float = 1
        static let brightnessPauseThreshold: Float = 0.05
    }
}
func traceLog(_ message: String) {}
func extensionLog(_ message: String) { print(message) }

@main struct VideoRendererTests {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("fixture.mov")
        try await makeMovie(at: movie)
        try await testFirstFramePolicy(movie: movie)
        let root = CALayer()
        WallpaperSurfaceGeometry.update(root, size: CGSize(width: 96, height: 64), scale: 1)
        let renderer = try await VideoRenderer.create(rootLayer: root, videoURL: movie)
        defer { renderer.stop() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            renderer.start { result in continuation.resume(with: result.mapError { $0 as any Error }) }
        }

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

    static func testFirstFramePolicy(movie: URL) async throws {
        struct Request { let presentationMode = "locked"; let activityState = "suspended" }
        for iteration in 0..<12 {
            let manuallyPaused = iteration.isMultiple(of: 2)
            let context = OSAllocatedUnfairLock(initialState: WallpaperPlaybackContext())
            let root = CALayer()
            WallpaperSurfaceGeometry.update(root, size: CGSize(width: 96, height: 64), scale: 1)
            let renderer = try await VideoRenderer.create(rootLayer: root, videoURL: movie)
            defer { renderer.stop() }
            // The renderer was created while desktop state was stale. A cold
            // locked acquire supplies the state before first-frame readiness;
            // no distributed lock notification or subsequent UPDATE is sent.
            context.withLock { $0.apply(WallpaperPresentationRequest(Request()), previousMode: "default", isPreview: false) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                renderer.start(initialPolicy: {
                    let state = context.withLock { $0 }
                    return PlaybackPolicy.compute(
                        presentationMode: state.mode, activityState: state.activity,
                        isScreenLocked: state.isScreenLocked, isDisplayAsleep: state.isDisplayAsleep,
                        userPaused: manuallyPaused, alwaysPauseDesktop: true, alwaysPauseLockScreen: false,
                        pauseWhenOccluded: true, desktopOccluded: true, powerState: .init()
                    )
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

    static func drain(_ renderer: VideoRenderer) async {
        await withCheckedContinuation { continuation in
            renderer.completePendingCommands { continuation.resume() }
        }
    }

    static func makeMovie(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 96, AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 96, kCVPixelBufferHeightKey as String: 64
        ])
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<60 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error! }
                await Task.yield()
            }
            var pixel: CVPixelBuffer?
            precondition(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixel) == kCVReturnSuccess)
            CVPixelBufferLockBaseAddress(pixel!, [])
            memset(CVPixelBufferGetBaseAddress(pixel!), Int32(frame * 4), CVPixelBufferGetDataSize(pixel!))
            CVPixelBufferUnlockBaseAddress(pixel!, [])
            precondition(adaptor.append(pixel!, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        precondition(writer.status == .completed, writer.error?.localizedDescription ?? "Movie fixture failed")
    }
}
