// SPDX-License-Identifier: MIT
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Opt-in labels, transport state and a five-color summary of any local
/// artwork. A wallpaper receives no artwork bytes, player identifier, URL
/// or control handle.
@MainActor
final class SceneMediaDelivery {
    private var delivery: Task<Void, Never>?
    private weak var channel: FileHandle?

    static func enabled(consent: Bool, environment: [String: String], capabilities: Set<String>,
                        executable: URL, host: URL = Bundle.main.bundleURL) -> Bool {
        let helper = host.resolvingSymlinksInPath().appendingPathComponent(
            "Contents/Helpers/KeiraSceneRenderer.app/Contents/MacOS/KeiraSceneRenderer")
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
            let colors: [UInt32]?
        }
        let command = "set-media-v1"
        let track: Track?
    }

    static let clear = Data("{\"command\":\"set-media-v1\"}\n".utf8)

    static func packet(_ source: WebMediaIntegrationSnapshot, palette: [UInt32]? = nil) -> Data {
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
        for limit in [160, 96, 64, 32, 16] {
            let track = Update.Track(state: snapshot.playbackState.rawValue,
                                     title: label(snapshot.title, limit), artist: label(snapshot.artist, limit),
                                     albumTitle: label(snapshot.albumTitle, limit), albumArtist: label(snapshot.albumArtist, limit),
                                     duration: duration, position: duration > 0 ? min(position, duration) : position,
                                     colors: snapshot.playbackState == .stopped ? nil : palette)
            if var data = try? encoder.encode(Update(track: track)), data.count < 512 {
                data.append(0x0A)
                return data
            }
        }
        return clear
    }

    /// Only decode a small thumbnail of embedded, bounded PNG/JPEG data.
    /// Do not use track URLs, network fetches or player-control APIs.
    nonisolated static func palette(_ data: Data) -> [UInt32]? {
        let header = [kCGImageSourceShouldCache: false] as CFDictionary
        guard !data.isEmpty, data.count <= 4_194_304,
              data.starts(with: [255, 216, 255]) || data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(data as CFData, header),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier].contains(type),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, header) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
              let height = info[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height),
              width * height <= 32_000_000,
              let sample = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceThumbnailMaxPixelSize: 24,
                  kCGImageSourceShouldCache: false,
                  kCGImageSourceCreateThumbnailFromImageAlways: true
              ] as CFDictionary),
              (1...24).contains(sample.width), (1...24).contains(sample.height),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 96,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 24, height: 24))
        var histogram = [UInt32: Int]()
        for offset in stride(from: 0, to: 24 * 96, by: 4) where pixels[offset + 3] > 127 {
            let red = UInt32(pixels[offset] & 0xf0) << 16
            let green = UInt32(pixels[offset + 1] & 0xf0) << 8
            let blue = UInt32(pixels[offset + 2] & 0xf0)
            histogram[red | green | blue, default: 0] += 1
        }
        let ranked = histogram.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        guard let primary = ranked.first?.key else { return nil }
        let colors = (0..<3).map { ranked[$0 % ranked.count].key }
        func linear(_ byte: UInt32) -> Double {
            let c = Double(byte & 255) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = linear(primary >> 16) * 0.2126 + linear(primary >> 8) * 0.7152 + linear(primary) * 0.0722
        let ink: UInt32 = luminance > 0.179 ? 0 : 0xffffff
        return colors + [ink, ink]
    }

    func start(pipe: FileHandle,
               snapshot: @escaping @Sendable () async -> WebMediaIntegrationSnapshot = WebMediaIntegrationProvider.currentSnapshot) {
        guard delivery == nil else { return }
        channel = pipe
        delivery = Task { @MainActor [weak pipe] in
            var lastImage: Data?
            var colors: [UInt32]?
            while !Task.isCancelled, let pipe {
                let sample = await snapshot()
                let image = sample.enabled && sample.playbackState != .stopped ? sample.sceneArtworkData : nil
                if image != lastImage {
                    lastImage = image
                    colors = await Task.detached(priority: .utility) {
                        image.flatMap(Self.palette)
                    }.value
                }
                // Permission, display or project may have changed while
                // waiting for the media reader.
                guard !Task.isCancelled else { return }
                _ = SceneSpectrumDelivery.send(Self.packet(sample, palette: colors), to: pipe.fileDescriptor)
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
