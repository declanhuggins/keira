// SPDX-License-Identifier: MIT
import Foundation

/// Metadata has its own permission. A wallpaper receives only labels and
/// transport state, never a player identifier, URL, artwork or control handle.
@MainActor
final class SceneMediaDelivery {
    private var delivery: Task<Void, Never>?
    private weak var channel: FileHandle?

    static func enabled(consent: Bool, environment: [String: String], capabilities: Set<String>,
                        executable: URL, host: URL = Bundle.main.bundleURL) -> Bool {
        let helper = host.resolvingSymlinksInPath().appendingPathComponent(
            "Contents/Helpers/KEIRASceneRenderer.app/Contents/MacOS/KEIRASceneRenderer")
        return consent && environment["SCENE_JS_RUNTIME"] == "1" && capabilities.contains("host-media-v1")
            && environment["KEIRA_SCENE_PREPARE"] != "1" && environment["KEIRA_SCENE_PREVIEW_SURFACE"] != "1"
            && environment["KEIRA_SCENE_RENDITION_PIXEL_WIDTH"] == nil
            && executable.resolvingSymlinksInPath().path == helper.path
    }

    private struct Update: Encodable {
        struct Track: Encodable {
            let state: Int
            let title, artist, albumTitle, albumArtist: String
            let duration, position: Double
        }
        let command = "set-media-v1"
        let track: Track?
    }

    static let clear = Data("{\"command\":\"set-media-v1\"}\n".utf8)

    static func packet(_ source: WebMediaIntegrationSnapshot) -> Data {
        guard source.enabled else { return clear }
        let snapshot = source.playbackState == .stopped ? .stopped : source
        func seconds(_ value: Double) -> Double {
            value.isFinite ? min(2_592_000, max(0, value.rounded(.down))) : 0
        }
        let duration = seconds(snapshot.duration)
        let position = seconds(snapshot.position)
        // Leave room for JSON escaping, never split a UTF-8 scalar, and keep
        // the entire line within the same atomic pipe bound as the spectrum.
        func label(_ input: String, _ limit: Int) -> String {
            var text = ""
            for scalar in input.unicodeScalars.prefix(limit) {
                guard text.utf8.count + scalar.utf8.count <= limit else { break }
                text.unicodeScalars.append(CharacterSet.controlCharacters.contains(scalar) ? " " : scalar)
            }
            return text
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        for limit in [160, 96, 64, 32] {
            let track = Update.Track(state: snapshot.playbackState.rawValue,
                                     title: label(snapshot.title, limit), artist: label(snapshot.artist, limit),
                                     albumTitle: label(snapshot.albumTitle, limit), albumArtist: label(snapshot.albumArtist, limit),
                                     duration: duration, position: duration > 0 ? min(position, duration) : position)
            if var data = try? encoder.encode(Update(track: track)), data.count < 512 {
                data.append(0x0A)
                return data
            }
        }
        return clear
    }

    func start(pipe: FileHandle,
               snapshot: @escaping @Sendable () async -> WebMediaIntegrationSnapshot = WebMediaIntegrationProvider.currentSnapshot) {
        guard delivery == nil else { return }
        channel = pipe
        delivery = Task { @MainActor [weak pipe] in
            while !Task.isCancelled, let pipe {
                let sample = await snapshot()
                // Permission, display or project may have changed while
                // waiting for the media reader.
                guard !Task.isCancelled else { return }
                _ = SceneSpectrumDelivery.send(Self.packet(sample), to: pipe.fileDescriptor)
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func stop() {
        delivery?.cancel()
        delivery = nil
        if let channel { _ = SceneSpectrumDelivery.send(Self.clear, to: channel.fileDescriptor) }
        channel = nil
    }

    deinit { delivery?.cancel() }
}
