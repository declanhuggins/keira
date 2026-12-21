// SPDX-License-Identifier: MIT
import Foundation
import SceneDrawing

/// Decode exact types. JSON booleans and numbers must never substitute for
/// each other in consent, mute, scaling or framing fields.
struct Envelope: Decodable {
    let command: String
    let requestToken: String?
}

struct PropertyUpdate: Decodable {
    let properties: [String: String]
    static func validate(_ properties: [String: String]) throws {
        guard properties.count <= 512, properties.allSatisfy({
            !$0.key.isEmpty && $0.key.utf8.count <= 256 && $0.value.utf8.count <= 16384
                && !$0.key.utf8.contains(0) && !$0.value.utf8.contains(0)
        }) else { throw ProviderError.configuration("properties") }
    }
}

struct PointerUpdate: Decodable {
    enum Phase: String, Decodable { case move, down, up }
    let x: Double
    let y: Double
    let phase: Phase?
}

/// A preview's host can write a press and release in the same pipe read.
/// Coalesce movement, but keep each edge at its own position for hit testing.
struct PreviewPointer {
    struct Sample {
        let position: CGPoint
        let down: Bool
    }

    private var latest: Sample?
    private var edges = [Sample]()

    mutating func accept(_ update: PointerUpdate) -> Bool {
        guard (0...1).contains(update.x), (0...1).contains(update.y) else { return false }
        let wasDown = latest?.down ?? false
        let down = switch update.phase ?? .move {
        case .move: wasDown
        case .down: true
        case .up: false
        }
        let sample = Sample(position: CGPoint(x: update.x, y: update.y), down: down)
        latest = sample
        if down != wasDown {
            if edges.count == 8 {
                // Drop the oldest complete gesture. Retain a release for a
                // press already delivered to the scene, even under overload.
                let start = edges[0].down ? 0 : 1
                edges.removeSubrange(start..<(start + 2))
            }
            edges.append(sample)
        }
        return true
    }

    mutating func nextFrame() -> Sample? {
        edges.isEmpty ? latest : edges.removeFirst()
    }
}

struct MuteUpdate: Decodable { let muted: Bool }
struct SpectrumUpdate: Decodable {
    let bins: Data
    let peaks: Data?

    var levels: [Float]? {
        guard bins.count == 128 else { return nil }
        guard let peaks else { return bins.map { Float($0) / 255 } }
        guard peaks.count == bins.count else { return nil }
        var result = [Float]()
        result.reserveCapacity(128)
        for (level, peak) in zip(bins, peaks) {
            guard peak == 0 || level == 255 else { return nil }
            result.append(Float(level) / 255 + Float(peak) / 51)
        }
        return result
    }
}

struct MediaUpdate: Decodable {
    private struct Track: Decodable {
        let state: Int
        let title, artist, albumTitle, albumArtist: String
        let duration, position: Double
        let colors: [UInt32]?
    }
    private let track: Track?

    static func read(_ data: Data) throws -> SceneMediaState? {
        guard data.count < 512 else { throw ProviderError.configuration("media") }
        guard let track = try JSONDecoder().decode(Self.self, from: data).track else { return nil }
        let labels = [track.title, track.artist, track.albumTitle, track.albumArtist]
        guard let playback = SceneMediaState.Playback(rawValue: track.state),
              labels.allSatisfy({ $0.utf8.count <= 160 && $0.rangeOfCharacter(from: .controlCharacters) == nil }),
              (0...2_592_000).contains(track.duration), (0...2_592_000).contains(track.position),
              track.duration.rounded(.down) == track.duration, track.position.rounded(.down) == track.position,
              track.duration == 0 || track.position <= track.duration,
              playback != .stopped || (labels.allSatisfy(\.isEmpty) && track.duration == 0 && track.position == 0)
        else { throw ProviderError.configuration("media") }
        return try SceneMediaState(playback: playback, title: track.title, artist: track.artist,
                                   albumTitle: track.albumTitle, albumArtist: track.albumArtist,
                                   duration: track.duration, position: track.position, colors: track.colors)
    }
}

struct LivePresentation: Decodable {
    let outputScalingMode: Int
    let freeFraming: Bool
    let horizontalPosition, verticalPosition, zoom: Double
    let flippedHorizontally: Bool
    let imageFilter, tintHex: String
    let imageFilterStrength: Double?
    let tintStrength, brightness, contrast, saturation, hueShift, audioVolume, playbackRate: Double

    func applying(to base: Launch) throws -> Launch {
        let strength = imageFilterStrength ?? 1
        guard (0...2).contains(outputScalingMode), (-1...1).contains(horizontalPosition),
              (-1...1).contains(verticalPosition), (0.1...4).contains(zoom), (0...1).contains(strength),
              (0...1).contains(tintStrength), (-1...1).contains(brightness), (0...2).contains(contrast),
              (0...2).contains(saturation), (-180...180).contains(hueShift), (0...1).contains(audioVolume),
              (0.25...2).contains(playbackRate), imageFilter.utf8.count <= 128,
              tintHex.utf8.count == 7, tintHex.first == "#", tintHex.dropFirst().allSatisfy(\.isHexDigit),
              let tint = UInt32(tintHex.dropFirst(), radix: 16) else {
            throw ProviderError.configuration("presentation")
        }
        var next = base
        next.scaling = outputScalingMode
        next.pan = freeFraming ? CGPoint(x: horizontalPosition, y: verticalPosition) : .zero
        next.zoom = freeFraming ? zoom : 1
        next.flip = flippedHorizontally
        next.filter = imageFilter
        next.filterStrength = strength
        next.tint = tint
        next.tintStrength = tintStrength
        next.hue = hueShift
        next.adjustments = (brightness, saturation, contrast)
        next.volume = audioVolume
        next.rate = playbackRate
        return next
    }
}

struct ProjectChange: Decodable {
    struct Session: Decodable {
        let entryID, path, token: String
    }
    let projectManifestPath: String
    let requestToken: String
    let properties: [String: String]
    let muted: Bool
    let outputScalingMode: Int
    let presentation: LivePresentation?
    let nativeWallpaperSession: Session?
    let fallbackSnapshotPath: String?

    func validate(current: Launch, channel: HostChannel) throws -> (Launch, URL?) {
        guard !current.prepare, UUID(uuidString: requestToken) != nil, (0...2).contains(outputScalingMode),
              projectManifestPath.hasPrefix("/"), projectManifestPath.utf8.count <= 4096,
              !projectManifestPath.utf8.contains(0), !projectManifestPath.split(separator: "/").contains(".."),
              projectManifestPath.hasSuffix("/project.json"),
              (nativeWallpaperSession != nil) == (current.session != nil)
        else { throw ProviderError.configuration("replacement") }
        try PropertyUpdate.validate(properties)
        var next = try presentation?.applying(to: current) ?? current
        next.project = URL(fileURLWithPath: projectManifestPath)
        next.properties = properties
        next.scaling = outputScalingMode
        next.muted = muted
        if let session = nativeWallpaperSession {
            next.session = try NativeSession(entry: session.entryID, path: session.path,
                                             token: session.token, display: current.display)
        }
        let dest = try fallbackSnapshotPath.map { raw -> URL in
            let url = try HostChannel.output(raw, prefix: ".scene-first-frame-", suffix: ".png")
            guard let initial = channel.poster, url.deletingLastPathComponent() == initial.deletingLastPathComponent(),
                  url != initial else { throw ProviderError.output }
            return url
        }
        return (next, dest)
    }
}
