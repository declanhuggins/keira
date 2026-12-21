import Darwin
import Foundation

/// Native-only metadata. No service accepts a source, URL, or command from a wallpaper.
struct SystemNowPlaying: Decodable, Sendable {
    static let maximumBytes = 6 * 1024 * 1024
    let bundleIdentifier: String
    let parentApplicationBundleIdentifier: String?
    let title: String
    let artist: String?
    let album: String?
    let genre: String?
    let playing: Bool
    let playbackRate: Double?
    let elapsedTimeMicros: Double?
    let durationMicros: Double?
    let timestampEpochMicros: Double?
    let mediaType: String?
    let isAdvertisement: Bool?
    let artworkData: String?

    private struct Event: Decodable {
        let type: String
        let diff: Bool
        let payload: SystemNowPlaying?
    }

    static func decode(_ data: Data, stream: Bool = false) -> [Self] {
        guard !data.isEmpty, data.count <= maximumBytes else { return [] }
        let decoder = JSONDecoder()
        if stream {
            guard let event = try? decoder.decode(Event.self, from: data), event.type == "data",
                  !event.diff, let item = event.payload else { return [] }
            return [item]
        }
        if let item = try? decoder.decode(Self.self, from: data) { return [item] }
        return (try? decoder.decode([Self].self, from: data)) ?? []
    }

    // A short read is a complete update when it ends in a newline. Waiting
    // for the whole buffer or EOF stalls a quiet, long-lived event stream.
    static func consume(_ input: FileHandle, emit: (SystemNowPlaying?) -> Void) {
        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(input.fileDescriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            var remaining = buffer.prefix(count)
            while let newline = remaining.firstIndex(of: 10) {
                guard line.count + newline - remaining.startIndex <= maximumBytes else { return }
                line.append(contentsOf: remaining[..<newline])
                emit(decode(line, stream: true).first)
                line.removeAll(keepingCapacity: true)
                remaining = remaining[remaining.index(after: newline)...]
            }
            guard line.count + remaining.count <= maximumBytes else { return }
            line.append(contentsOf: remaining)
        }
    }

    var source: String {
        if let parentApplicationBundleIdentifier, !parentApplicationBundleIdentifier.isEmpty {
            return parentApplicationBundleIdentifier
        }
        return bundleIdentifier
    }

    func snapshot(allowed: Set<WebMediaPlayer>, now: Date) -> WebMediaIntegrationSnapshot? {
        let player = WebMediaPlayer(rawValue: source) ?? WebMediaPlayer(rawValue: bundleIdentifier) ?? .nowPlaying
        guard allowed.contains(player), player != .otherAudio, isAdvertisement != true,
              [source, bundleIdentifier].allSatisfy({
                  !$0.isEmpty && $0.utf8.count <= 255 && !$0.hasPrefix("com.keiraengine.keira")
                      && !$0.hasPrefix("keira:") && !$0.contains("/") && !$0.contains("\0")
              }) else { return nil }
        func clean(_ field: String?) -> String {
            guard let field, field.utf8.count <= 1024, !field.contains("://"), !field.hasPrefix("/"),
                  !field.contains("\0") else { return "" }
            return field.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var result = WebMediaIntegrationSnapshot()
        result.title = clean(title)
        guard !result.title.isEmpty else { return nil }
        result.player = player
        result.sourceBundle = source
        result.artist = clean(artist)
        result.albumArtist = result.artist
        result.albumTitle = clean(album)
        result.genres = clean(genre)
        let video = mediaType == "kMRMediaRemoteNowPlayingInfoTypeVideo" || player == .tv
        let audio = mediaType == "kMRMediaRemoteNowPlayingInfoTypeAudio"
        if video {
            result.contentType = "video"
        } else if audio || player.isMusic {
            result.contentType = "music"
        } else if player == .nowPlaying {
            // Browsers often omit mediaType. Require both artist and album for
            // an untyped music candidate. A page title alone is never a song.
            result.contentType = mediaType == nil && !result.artist.isEmpty && !result.albumTitle.isEmpty ? "music" : ""
        } else {
            result.contentType = player.contentType(for: result.title)
        }
        let duration = (durationMicros ?? 0) / 1e6
        var position = (elapsedTimeMicros ?? 0) / 1e6
        let rate = playbackRate ?? 1
        guard (0...31_536_000).contains(duration), (0...31_536_000).contains(position),
              (0...16).contains(rate) else { return nil }
        if playing, elapsedTimeMicros != nil, let stamp = timestampEpochMicros {
            let offset = now.timeIntervalSince1970 - stamp / 1e6
            if (0...31_536_000).contains(offset) { position += offset * rate }
        }
        result.playbackState = playing ? .playing : .paused
        result.duration = duration
        result.position = min(duration > 0 ? duration : 31_536_000, position)
        if let artworkData, artworkData.utf8.count <= 5_592_408,
           let data = Data(base64Encoded: artworkData), data.count <= 4_194_304,
           data.starts(with: [255, 216, 255]) || data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
            result.sceneArtworkData = data
            result.artwork = .embedded(data)
        }
        return result
    }
}

/// Only the main application's signed bundle can provide the adapter. In
/// tests, source-only builds and installations without it, use native readers.
enum NowPlayingAdapter {
    static func process(arguments: [String]) -> Process? {
        guard let script = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl"),
              let framework = Bundle.main.privateFrameworksURL?.appendingPathComponent("MediaRemoteAdapter.framework"),
              FileManager.default.fileExists(atPath: framework.appendingPathComponent("MediaRemoteAdapter").path)
        else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [script.path, framework.path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    // The system's selected session can be paused while another player is active.
    static func read(source: String?, allowed: Set<WebMediaPlayer>) -> SystemNowPlaying? {
        var args = ["get", "--micros"]
        if let source { args.append("--bundle-id=" + source) }
        guard !Task.isCancelled, let process = process(arguments: args) else { return nil }
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: timeout)
            defer {
                timeout.cancel()
                try? pipe.fileHandleForReading.close()
                if process.isRunning { process.terminate() }
            }
            var data = Data()
            while let part = try pipe.fileHandleForReading.read(upToCount: 65536), !part.isEmpty {
                guard !Task.isCancelled, data.count + part.count <= SystemNowPlaying.maximumBytes else { return nil }
                data.append(part)
            }
            let records = SystemNowPlaying.decode(data)
                .filter { source == nil || $0.source == source }
                .filter { $0.snapshot(allowed: allowed, now: Date()) != nil }
            return records.first(where: { $0.playing }) ?? records.first
        } catch { return nil }
    }
}

/// A single event stream per app, active only while a visible wallpaper
/// requests media. A full packet replaces the preceding track and its image.
@MainActor
final class NowPlayingMonitor {
    private var process: Process?
    private var events: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var retryAfter = Date.distantPast
    private var received = Date.distantPast
    private var lastUse = ContinuousClock.now
    private var record: SystemNowPlaying?
    private(set) var revision = 0
    var needsRefresh: Bool { Date().timeIntervalSince(received) >= (process == nil ? 2 : 30) }

    func current(allowed: Set<WebMediaPlayer>) -> WebMediaIntegrationSnapshot? {
        guard allowed.contains(.nowPlaying) else { stop(); return nil }
        lastUse = .now
        if process == nil, Date() >= retryAfter { listen() }
        // Periodically recheck a silent stream, including after sleep.
        guard Date().timeIntervalSince(received) < 30 else { return nil }
        return record?.snapshot(allowed: allowed, now: Date())
    }

    func refresh(_ value: SystemNowPlaying?) {
        revision &+= 1
        record = value
        received = Date()
    }

    func stop() {
        expiry?.cancel()
        expiry = nil
        events?.cancel()
        events = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        record = nil
        received = .distantPast
    }

    private func listen() {
        retryAfter = Date().addingTimeInterval(10)
        guard let child = NowPlayingAdapter.process(arguments: ["stream", "--micros", "--no-diff", "--debounce=100"]) else { return }
        let pipe = Pipe()
        child.standardOutput = pipe
        do { try child.run() } catch { return }
        process = child
        let (updates, writer) = AsyncStream<SystemNowPlaying?>.makeStream(bufferingPolicy: .bufferingNewest(1))
        DispatchQueue.global(qos: .utility).async {
            let handle = pipe.fileHandleForReading
            defer { try? handle.close(); writer.finish() }
            SystemNowPlaying.consume(handle) { writer.yield($0) }
        }
        events = Task { [weak self] in
            for await value in updates {
                guard let self, self.process === child, !Task.isCancelled else { return }
                refresh(value)
            }
            guard let self, self.process === child else { return }
            stop()
        }
        expiry = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self else { return }
                if lastUse.duration(to: .now) >= .seconds(3) { stop(); return }
            }
        }
    }
}
