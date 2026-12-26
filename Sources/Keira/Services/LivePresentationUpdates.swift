import Foundation

/// NSSlider tracks continuously. Do not reset a debounce timer on every
/// sample: deliver the first position and the newest pending value per tick.
final class LivePresentationUpdates {
    private typealias Sample = (String, WallpaperPresentation)
    private let input: AsyncStream<Sample>.Continuation
    private let worker: Task<Void, Never>

    init(publish: @escaping @Sendable (String, WallpaperPresentation) async -> Void) {
        let (stream, continuation) = AsyncStream<Sample>.makeStream(bufferingPolicy: .bufferingNewest(1))
        input = continuation
        worker = Task.detached(priority: .userInitiated) {
            for await (id, value) in stream {
                guard !Task.isCancelled else { return }
                await publish(id, value)
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }

    func submit(projectID: String, presentation: WallpaperPresentation) {
        input.yield((projectID, presentation))
    }

    deinit {
        input.finish()
        worker.cancel()
    }
}
