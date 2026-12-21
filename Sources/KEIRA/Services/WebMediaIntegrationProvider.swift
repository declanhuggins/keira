import AppKit
import UniformTypeIdentifiers

/// The source and artwork locator stay on the native side of the Web bridge.
struct WebMediaIntegrationSnapshot: Equatable, Sendable {
    enum PlaybackState: Int, Sendable {
        case stopped = 0
        case playing = 1
        case paused = 2
    }

    var enabled = true
    var player: WebMediaPlayer?
    var sourceBundle: String?
    var title = ""
    var artist = ""
    var subtitle = ""
    var albumTitle = ""
    var albumArtist = ""
    var genres = ""
    var contentType = "music"
    var playbackState: PlaybackState = .stopped
    var position = 0.0
    var duration = 0.0
    // Native-only. Neither player identifiers nor image URLs go to wallpaper scripts.
    var artwork: WebArtworkSource?
    var sceneArtworkData: Data?
    var thumbnailDataURL = "data:image/png;base64,"
    var primaryColor = "#000000"
    var secondaryColor = "#000000"
    var tertiaryColor = "#000000"
    var textColor = "#000000"
    var highContrastColor = "#000000"

    var needsNativeMetadata: Bool {
        (player?.isMusic == true && artist.isEmpty) ||
        ((player == .music || player == .spotify) && artwork == nil)
    }

    func fillingMissingFields(from native: Self?) -> Self {
        guard let native, native.player == player, native.title == title,
              artist.isEmpty || artist == native.artist,
              albumTitle.isEmpty || native.albumTitle.isEmpty || albumTitle == native.albumTitle else { return self }
        var result = self
        if result.artist.isEmpty { result.artist = native.artist }
        if result.albumArtist.isEmpty { result.albumArtist = native.albumArtist }
        if result.albumTitle.isEmpty { result.albumTitle = native.albumTitle }
        if result.artwork == nil { result.artwork = native.artwork }
        if result.duration == 0 { result.duration = native.duration; result.position = native.position }
        return result
    }

    static let stopped = WebMediaIntegrationSnapshot()
    static let disabled = WebMediaIntegrationSnapshot(enabled: false)

    var javascriptPayload: String? {
        javascriptPayload(includeThumbnail: true)
    }

    func javascriptPayload(includeThumbnail: Bool) -> String? {
        var object: [String: Any] = [
            "status": ["enabled": enabled],
            "properties": [
                "title": title,
                "artist": artist,
                "subTitle": subtitle,
                "albumTitle": albumTitle,
                "albumArtist": albumArtist,
                "genres": genres,
                "contentType": contentType,
            ],
            "thumbnail": [
                "thumbnail": thumbnailDataURL,
                "primaryColor": primaryColor,
                "secondaryColor": secondaryColor,
                "tertiaryColor": tertiaryColor,
                "textColor": textColor,
                "highContrastColor": highContrastColor,
            ],
            "playback": ["state": playbackState.rawValue],
            "timeline": ["position": position, "duration": duration],
        ]
        if !includeThumbnail { object["thumbnail"] = nil }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let result = String(data: data, encoding: .utf8) else {
            return nil
        }
        return result
    }
}

/// Only the original two players are included in an existing metadata grant.
/// Other apps require individual opt-in, even when they are already running.
enum WebMediaPlayer: String, CaseIterable, Sendable {
    case spotify = "com.spotify.client"
    case music = "com.apple.Music"
    case swinsian = "com.swinsian.Swinsian"
    case tv = "com.apple.TV"
    case quickTime = "com.apple.QuickTimePlayerX"
    case vlc = "org.videolan.vlc"
    case nowPlaying = "keira:nowPlaying"
    case otherAudio = "keira:audio"

    var name: String {
        switch self {
        case .spotify: "Spotify"
        case .music: "Apple Music"
        case .swinsian: "Swinsian"
        case .tv: "Apple TV"
        case .quickTime: "QuickTime Player"
        case .vlc: "VLC"
        case .nowPlaying: "Browsers and other Now Playing apps"
        case .otherAudio: "Other audio apps (app name only)"
        }
    }

    var isMusic: Bool { self == .music || self == .spotify || self == .swinsian }

    func contentType(for title: String) -> String {
        if isMusic { return "music" }
        if self == .tv { return "video" }
        // QuickTime and VLC can play either. The Web contract uses an empty
        // string when the player doesn't supply enough information.
        guard let type = UTType(filenameExtension: (title as NSString).pathExtension) else { return "" }
        if type.conforms(to: .audio) { return "music" }
        if type.conforms(to: .movie) { return "video" }
        return ""
    }

    static let preference = "web.mediaPlayers.v1"

    static func allowed(in defaults: UserDefaults) -> Set<Self> {
        guard let stored = defaults.object(forKey: preference) else { return [.music, .spotify] }
        return Set((stored as? [String] ?? []).compactMap(Self.init(rawValue:)))
    }
}

/// Poll order and window focus must not make an established session oscillate.
struct WebMediaSelection {
    private var previousPlaying = Set<WebMediaPlayer>()
    private var selected: WebMediaPlayer?
    private var previousSource: String?

    mutating func choose(
        _ samples: [WebMediaPlayer: WebMediaIntegrationSnapshot], frontmost: WebMediaPlayer? = nil,
        output: Set<WebMediaPlayer> = []
    ) -> WebMediaIntegrationSnapshot {
        var playing = Set(samples.compactMap { $1.playbackState == .playing ? $0 : nil })
        if playing.count > 1 { playing.remove(.otherAudio) }
        var started = playing.subtracting(previousPlaying)
        let source = samples[.nowPlaying]?.sourceBundle
        if source != previousSource, playing.contains(.nowPlaying) { started.insert(.nowPlaying) }
        previousSource = source
        previousPlaying = playing
        // VLC and QuickTime have a playing Boolean. An open, idle document
        // isn't a paused session unless we have actually seen it play.
        let eligible = Set(samples.compactMap { player, sample -> WebMediaPlayer? in
            guard sample.playbackState == .paused else { return nil }
            if (player == .quickTime || player == .vlc) && selected != player { return nil }
            return player
        })
        let candidates = !started.isEmpty ? started : (!playing.isEmpty ? playing : eligible)
        let active = candidates.intersection(output)
        let verified = active.count == 1 ? active.first : nil
        selected = [selected, verified, frontmost].compactMap { $0 }.first(where: candidates.contains)
            ?? WebMediaPlayer.allCases.first(where: candidates.contains)
        guard let selected, var snapshot = samples[selected] else { return .stopped }
        snapshot.player = selected
        return snapshot
    }
}

/// Preserve the system selection for general media wallpapers. A lyrics
/// wallpaper can use an active song while a video owns the system tile.
struct WebMediaChoice: Sendable {
    let primary: WebMediaIntegrationSnapshot
    let song: WebMediaIntegrationSnapshot
    static let stopped = WebMediaChoice(primary: .stopped, samples: [:])

    init(primary: WebMediaIntegrationSnapshot, samples: [WebMediaPlayer: WebMediaIntegrationSnapshot]) {
        self.primary = primary
        if primary.playbackState == .playing && primary.contentType != "music" {
            song = WebMediaPlayer.allCases.lazy.compactMap { samples[$0] }.first {
                $0.playbackState == .playing && $0.contentType == "music" && !$0.artist.isEmpty
            } ?? primary
        } else {
            song = primary
        }
    }
}

/// One poll across displays. Each player is queried separately, so an app
/// declining Automation access cannot suppress the other players' results.
@MainActor
final class WebMediaIntegrationProvider {
    private static let shared = WebMediaIntegrationProvider()
    private let monitor = NowPlayingMonitor()
    private var selection = WebMediaSelection()

    static func reset() {
        shared.generation &+= 1
        shared.active?.cancel()
        shared.active = nil
        shared.monitor.stop()
        shared.selection = WebMediaSelection()
        shared.latest = .stopped
        shared.lastPoll = nil
    }
    private var active: Task<WebMediaChoice, Never>?
    private var latest: WebMediaChoice = .stopped
    private var lastPoll: ContinuousClock.Instant?
    private var sources = Set<WebMediaPlayer>()
    private var generation = 0

    nonisolated static func currentSnapshot() async -> WebMediaIntegrationSnapshot {
        await shared.poll().primary
    }

    nonisolated static func currentMusicSnapshot() async -> WebMediaIntegrationSnapshot {
        await shared.poll().song
    }

    private func poll() async -> WebMediaChoice {
        let allowed = WebMediaPlayer.allowed(in: .standard)
        if sources != allowed {
            Self.reset()
            sources = allowed
        }
        if let active { return await active.value }
        if let lastPoll, lastPoll.duration(to: .now) < .milliseconds(400) { return latest }

        let current = generation
        let foreground = NSWorkspace.shared.frontmostApplication?.bundleIdentifier.flatMap(WebMediaPlayer.init)
        var running: [WebMediaPlayer: pid_t] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, let player = WebMediaPlayer(rawValue: id),
                allowed.contains(player), !app.isTerminated, app.processIdentifier > 0 else { continue }
            running[player] = app.processIdentifier
        }
        let task = Task<WebMediaChoice, Never> { [running] in
            // Prefer Control Center when it has a playing, permitted session.
            // Check other players individually when it holds a paused session.
            var system = self.monitor.current(allowed: allowed)
            if allowed.contains(.nowPlaying), self.monitor.needsRefresh {
                let stamp = self.monitor.revision
                let value = await Task.detached(priority: .utility) {
                    NowPlayingAdapter.read(source: nil, allowed: allowed)
                }.value
                guard !Task.isCancelled, current == self.generation else { return .stopped }
                if self.monitor.revision == stamp { self.monitor.refresh(value) }
                system = self.monitor.current(allowed: allowed)
            }
            let chosen = system
            let ids = ApplicationAudioActivityProvider.activeProcessIDs()
            let apps = NSWorkspace.shared.runningApplications.filter { app in
                guard app.activationPolicy == .regular, ids.contains(app.processIdentifier),
                      let id = app.bundleIdentifier else { return false }
                return WebMediaPlayer(rawValue: id) == nil
            }
            // Other regular apps may have audio output even when the system
            // tile points at another, paused player. Never inspect tab lists.
            let alternateIDs = allowed.contains(.nowPlaying) && chosen?.playbackState != .playing
                ? Array(apps.compactMap(\.bundleIdentifier).filter { $0 != chosen?.sourceBundle }.prefix(3)) : []
            var samples = await withTaskGroup(
                of: WebMediaIntegrationSnapshot?.self
            ) { group in
                var results: [WebMediaPlayer: WebMediaIntegrationSnapshot] = [:]
                if let player = chosen?.player { results[player] = chosen }
                for (player, pid) in running {
                    if chosen?.player == player {
                        if let chosen, chosen.needsNativeMetadata {
                            group.addTask {
                                chosen.fillingMissingFields(from: WebPlayerReader.read(player, pid: pid))
                            }
                        }
                        continue
                    }
                    if chosen?.playbackState == .playing &&
                        (chosen?.contentType == "music" || !player.isMusic) { continue }
                    group.addTask {
                        if let item = NowPlayingAdapter.read(source: player.rawValue, allowed: allowed)?
                            .snapshot(allowed: allowed, now: Date()) {
                            if !item.needsNativeMetadata { return item }
                            return item.fillingMissingFields(from: WebPlayerReader.read(player, pid: pid))
                        }
                        return WebPlayerReader.read(player, pid: pid)
                    }
                }
                for id in alternateIDs {
                    group.addTask {
                        NowPlayingAdapter.read(source: id, allowed: allowed)?.snapshot(allowed: allowed, now: Date())
                    }
                }
                for await item in group {
                    guard let item, let player = item.player else { continue }
                    if player == .nowPlaying, let existing = results[player] {
                        guard item.playbackState == .playing else { continue }
                        if existing.playbackState == .playing,
                           (existing.sourceBundle ?? "") <= (item.sourceBundle ?? "") { continue }
                    }
                    results[player] = item
                }
                return results
            }
            guard !Task.isCancelled, current == self.generation,
                WebMediaPlayer.allowed(in: .standard) == allowed else { return WebMediaChoice.stopped }
            let output = Set(running.compactMap { ids.contains($0.value) ? $0.key : nil })
            if allowed.contains(.otherAudio),
               let app = apps.first(where: { $0.isActive }) ?? apps.first,
               let name = app.localizedName, !name.isEmpty {
                samples[.otherAudio] = WebMediaIntegrationSnapshot(
                    player: .otherAudio, title: String(name.prefix(96)), contentType: "", playbackState: .playing)
            }
            let primary: WebMediaIntegrationSnapshot
            if let chosen, chosen.playbackState == .playing, let player = chosen.player {
                primary = self.selection.choose([player: samples[player] ?? chosen])
            } else {
                primary = self.selection.choose(samples, frontmost: foreground, output: output)
            }
            self.latest = WebMediaChoice(primary: primary, samples: samples)
            self.lastPoll = .now
            return self.latest
        }
        active = task
        let result = await task.value
        if current == generation { active = nil }
        return result
    }
}

enum WebPlayerReader {
    private struct ScriptResult: Decodable {
        let state: String
        let title: String
        var artist: String?
        var album: String?
        var albumArtist: String?
        var genre: String?
        var cover: String?
        var musicID: String?
        var duration: Double?
        var position: Double?
    }

    // PID targeting avoids launching an app while polling. No script or
    // player identifiers come from the wallpaper. All times here are seconds.
    private static let script = #"""
    function run(args) {
      const app = Application(Number(args[0]));
      const id = args[1];
      if (!app.running() || app.id() !== id) return '';
      const value = (read, fallback = '') => {
        try { return read() ?? fallback; } catch (_) { return fallback; }
      };
      const text = read => String(value(read)).slice(0, 1024);
      const seconds = read => Math.max(0, Number(value(read, 0)) || 0);
      const stateOf = playing => playing ? 'playing' : 'paused';
      const label = name => name.includes('://') ? '' : name.split('/').pop();
      if (id === 'com.apple.QuickTimePlayerX') {
        const docs = app.documents;
        const count = Math.min(docs.length, 16);
        if (!count) return '';
        let doc = docs[0];
        for (let i = 0; i < count; i++) {
          if (value(() => docs[i].playing(), false)) { doc = docs[i]; break; }
        }
        return JSON.stringify({state: stateOf(doc.playing()), title: label(text(() => doc.name())),
          duration: seconds(() => doc.duration()), position: seconds(() => doc.currentTime())});
      }
      if (id === 'org.videolan.vlc') {
        return JSON.stringify({state: stateOf(app.playing()), title: label(text(() => app.nameOfCurrentItem())),
          duration: seconds(() => app.durationOfCurrentItem()), position: seconds(() => app.currentTime())});
      }
      const state = String(app.playerState()).toLowerCase();
      if (state !== 'playing' && state !== 'paused') return '';
      const track = app.currentTrack;
      const spotify = id === 'com.spotify.client';
      const music = id === 'com.apple.Music';
      return JSON.stringify({
        state, title: text(() => track.name()), artist: text(() => track.artist()),
        album: text(() => track.album()), albumArtist: text(() => track.albumArtist()),
        genre: spotify ? '' : text(() => track.genre()),
        cover: spotify ? text(() => track.artworkUrl()) : '',
        musicID: music ? text(() => track.persistentID()) : '',
        duration: seconds(() => track.duration()) / (spotify ? 1000 : 1),
        position: seconds(() => app.playerPosition())
      });
    }
    """#

    static func read(_ player: WebMediaPlayer, pid: pid_t) -> WebMediaIntegrationSnapshot? {
        guard !Task.isCancelled, player != .nowPlaying, player != .otherAudio else { return nil }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script, String(pid), player.rawValue]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            // Bound an unresponsive player's Apple Events. Only our own
            // short-lived reader is stopped, never the media application.
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: timeout)
            defer { timeout.cancel() }
            let bytes = try output.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0, !Task.isCancelled else { return nil }
            return decode(bytes, from: player)
        } catch { return nil }
    }

    static func decode(_ data: Data, from player: WebMediaPlayer) -> WebMediaIntegrationSnapshot? {
        guard data.count <= 64 * 1024, let result = try? JSONDecoder().decode(ScriptResult.self, from: data),
            ["playing", "paused"].contains(result.state),
            !result.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var snapshot = WebMediaIntegrationSnapshot()
        snapshot.player = player
        snapshot.contentType = player.contentType(for: result.title)
        if player == .spotify, let cover = result.cover, WebServiceRequest.spotifyCover(cover).url != nil {
            snapshot.artwork = .spotify(cover)
        } else if player == .music {
            if let id = result.musicID, id != "0000000000000000", id.wholeMatch(of: #/[A-Fa-f0-9]{16}/#) != nil {
                snapshot.artwork = .music(id)
            } else if let artist = result.artist, !artist.isEmpty {
                snapshot.artwork = .musicMetadata(result.title, artist, result.album ?? "")
            }
        }
        snapshot.title = result.title
        snapshot.artist = result.artist ?? ""
        snapshot.albumTitle = result.album ?? ""
        snapshot.albumArtist = result.albumArtist ?? ""
        if snapshot.albumArtist.isEmpty { snapshot.albumArtist = snapshot.artist }
        if snapshot.artist.isEmpty && player.isMusic { snapshot.artist = snapshot.albumArtist }
        snapshot.genres = result.genre ?? ""
        snapshot.playbackState = result.state == "playing" ? .playing : .paused
        snapshot.duration = max(0, result.duration ?? 0)
        snapshot.position = max(0, result.position ?? 0)
        if snapshot.duration > 0 { snapshot.position = min(snapshot.position, snapshot.duration) }
        return snapshot
    }
}
