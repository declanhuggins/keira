import CoreServices
import Foundation

/// A single recursive subscription per visible source workspace. Ignore the
/// paths from FSEvents. Only the usual snapshot importer can read a change.
@MainActor
enum EditorFolderMonitor {
    private final class Signal: Sendable {
        let output: AsyncStream<Void>.Continuation
        init(_ output: AsyncStream<Void>.Continuation) { self.output = output }
    }

    static func watch(_ folder: URL, ready: () -> Void = {}, changed: () -> Void) async -> Bool {
        let (events, output) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let signal = Signal(output)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(signal).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<Signal>.fromOpaque($0!).retain().toOpaque()) },
            release: { Unmanaged<Signal>.fromOpaque($0!).release() }, copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents)
        let stream = withExtendedLifetime(signal) {
            FSEventStreamCreate(nil, { _, info, _, _, _, _ in
                if let info { Unmanaged<Signal>.fromOpaque(info).takeUnretainedValue().output.yield(()) }
            }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, flags)
        }
        guard let stream else { return false }
        FSEventStreamSetDispatchQueue(stream, .main)
        defer {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        guard FSEventStreamStart(stream) else { return false }
        defer { FSEventStreamStop(stream) }
        ready()
        for await _ in events where !Task.isCancelled { changed() }
        return true
    }
}
