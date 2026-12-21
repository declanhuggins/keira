import Foundation

/// Public-API macOS media state exposed to Wallpaper Engine Web wallpapers.
///
/// macOS does not provide a public, system-wide equivalent of Windows' Global
/// System Media Transport Controls. Keira therefore queries the two scriptable
/// players its Scene renderer already supports (Music and Spotify) and exposes
/// the complete Wallpaper Engine listener contract with an empty/stopped
/// snapshot when neither player is available.
struct WebMediaIntegrationSnapshot: Equatable, Sendable {
    enum PlaybackState: Int, Sendable {
        case stopped = 0
        case playing = 1
        case paused = 2
    }

    var enabled = true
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
    var sceneArtworkData: Data?
    var thumbnailDataURL = "data:image/png;base64,"
    var primaryColor = "#000000"
    var secondaryColor = "#000000"
    var tertiaryColor = "#000000"
    var textColor = "#000000"
    var highContrastColor = "#000000"

    static let stopped = WebMediaIntegrationSnapshot()
    static let disabled = WebMediaIntegrationSnapshot(enabled: false)

    var javascriptPayload: String? {
        let object: [String: Any] = [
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
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let result = String(data: data, encoding: .utf8) else {
            return nil
        }
        return result
    }
}

enum WebMediaIntegrationProvider {
    private struct ScriptResult: Decodable {
        var active: Bool?
        var state: String?
        var title: String?
        var artist: String?
        var album: String?
        var albumArtist: String?
        var duration: Double?
        var position: Double?
    }

    /// JXA returns JSON, so track metadata cannot corrupt an ad-hoc delimiter
    /// protocol. The script intentionally reads metadata only and performs no
    /// network access or playback control.
    private static let script = #"""
    (() => {
      const read = (applicationName, durationScale) => {
        try {
          const app = Application(applicationName);
          if (!app.running()) return null;
          const rawState = String(app.playerState()).toLowerCase();
          if (rawState !== 'playing' && rawState !== 'paused') return null;
          const track = app.currentTrack;
          const value = (getter, fallback = '') => {
            try { const result = getter(); return result == null ? fallback : result; }
            catch (_) { return fallback; }
          };
          const duration = Number(value(() => track.duration(), 0)) / durationScale;
          const position = Number(value(() => app.playerPosition(), 0));
          return {
            active: true,
            state: rawState,
            title: String(value(() => track.name())),
            artist: String(value(() => track.artist())),
            album: String(value(() => track.album())),
            albumArtist: String(value(() => track.albumArtist(), value(() => track.artist()))),
            duration: Number.isFinite(duration) ? Math.max(0, duration) : 0,
            position: Number.isFinite(position) ? Math.max(0, position) : 0
          };
        } catch (_) { return null; }
      };
      return JSON.stringify(read('Spotify', 1000) || read('Music', 1) || { active: false });
    })();
    """#

    static func currentSnapshot() async -> WebMediaIntegrationSnapshot {
        await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-l", "JavaScript", "-e", script]
            process.standardOutput = output
            process.standardError = Pipe()

            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                return .stopped
            }
            guard process.terminationStatus == 0 else { return .stopped }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            guard let result = try? JSONDecoder().decode(ScriptResult.self, from: data),
                  result.active == true else {
                return .stopped
            }

            var snapshot = WebMediaIntegrationSnapshot()
            snapshot.title = result.title ?? ""
            snapshot.artist = result.artist ?? ""
            snapshot.albumTitle = result.album ?? ""
            snapshot.albumArtist = result.albumArtist ?? snapshot.artist
            snapshot.playbackState = result.state == "playing" ? .playing : .paused
            snapshot.duration = max(0, result.duration ?? 0)
            snapshot.position = min(max(0, result.position ?? 0), max(0, snapshot.duration))
            return snapshot
        }.value
    }
}
