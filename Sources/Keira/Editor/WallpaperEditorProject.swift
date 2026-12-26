import Foundation

/// Layer positions and extents are percentages of the canvas. Times in the
/// timeline are fractions of a loop, so changing duration preserves the motion.
struct EditorPose: Codable, Equatable, Sendable {
    var x = 50.0
    var y = 50.0
    var width = 100.0
    var height = 100.0
    var rotation = 0.0
    var opacity = 1.0

    static let xRange = -100.0...200.0
    static let sizeRange = 1.0...400.0
    static let rotationRange = -720.0...720.0

    var isValid: Bool {
        Self.xRange.contains(x) && Self.xRange.contains(y)
        && Self.sizeRange.contains(width) && Self.sizeRange.contains(height)
        && Self.rotationRange.contains(rotation) && (0...1).contains(opacity)
    }

    func interpolated(to end: Self, fraction: Double) -> Self {
        var value = self
        for field in [\Self.x, \.y, \.width, \.height, \.rotation, \.opacity] {
            let start = self[keyPath: field]
            value[keyPath: field] = start + (end[keyPath: field] - start) * fraction
        }
        return value
    }
}

struct EditorKeyframe: Codable, Equatable, Identifiable, Sendable {
    enum Curve: String, Codable, CaseIterable, Sendable {
        case linear, smooth, hold, path
    }
    var id = UUID()
    var time: Double
    var pose: EditorPose
    var curve: Curve = .smooth
}

struct EditorLayer: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case image, video, text, clock, shape, particles, shader, model, spectrum, nowPlaying

        var title: String { self == .nowPlaying ? "Now Playing" : rawValue.capitalized }

        var symbol: String {
            switch self {
            case .image: "photo"
            case .video: "film"
            case .text: "textformat"
            case .clock: "clock"
            case .spectrum: "waveform"
            case .nowPlaying: "music.note"
            case .shape: "square.on.circle"
            case .particles: "sparkles"
            case .shader: "function"
            case .model: "cube"
            }
        }
    }

    enum Blend: String, Codable, CaseIterable, Sendable {
        case normal, screen, multiply, overlay, lighten, difference
    }

    enum Shape: String, Codable, CaseIterable, Sendable {
        case rectangle, ellipse, diamond
    }

    enum Particle: String, Codable, CaseIterable, Sendable {
        case stars, snow, rain, embers
    }
    enum Mask: String, Codable, CaseIterable, Sendable {
        case alpha, luminance, inverted
    }
    enum Crop: String, Codable, CaseIterable, Sendable {
        case none, ellipse, diamond
    }

    var id = UUID()
    var name: String
    var kind: Kind
    var asset: UUID?
    var visible = true
    var locked = false
    var pose = EditorPose()
    var keys: [EditorKeyframe] = []
    var blend: Blend = .normal
    var color = 0xFFFFFF
    var text = "Hello, world"
    var font = "Helvetica Neue"
    var spectrum: EditorSpectrum?
    var mediaField: EditorMediaField?
    var shape: Shape = .ellipse
    var particle: Particle = .stars
    var count = 160
    var size = 3.0
    var speed = 1.0
    var wind = 0.0
    var tilt = 0.0
    var yaw = 0.0
    var modelMotion: EditorModelMotion?
    var glow = 0.0
    var parallax = 0.0
    var audio = 0.0
    var exposesVisibility = false
    var webBindings: [EditorWebBinding]?
    var fragment = ""
    var crop: Crop = .none
    var mask: UUID?
    var paintedFor: UUID?
    var puppet: EditorPuppet?
    var lettering: EditorLettering?
    var maskChannel: Mask = .luminance
    var strength = 0.5
    var usesTexture: Bool { kind == .image || kind == .video }
    var usesGPU: Bool { kind == .shader || kind == .model || mask != nil || puppet != nil || !fragment.isEmpty }

    static func make(_ kind: Kind, name: String? = nil) -> Self {
        var layer = Self(name: name ?? kind.title, kind: kind)
        switch kind {
        case .nowPlaying:
            layer.pose.width = 60
            layer.pose.height = 12
            layer.text = ""
            layer.mediaField = .title
        case .spectrum:
            layer.pose.width = 70
            layer.pose.height = 25
            layer.color = 0x68C7FF
            layer.spectrum = EditorSpectrum()
        case .text, .clock:
            layer.pose.width = 60
            layer.pose.height = 16
        case .shape, .model:
            layer.pose.width = 36
            layer.pose.height = 64
            layer.color = 0x98D1FF
        case .shader:
            layer.fragment = Self.aurora
            layer.color = 0x398BF0
        default: break
        }
        return layer
    }

    static let aurora = """
    // uv runs from 0 to 1. time is in seconds.
    float wave = 0.48 + 0.13 * sin(uv.x * 4.0 + phase);
    wave += 0.08 * cos(phase * 2.0 - uv.x * 7.0);
    float band = exp(-abs(uv.y - wave) * 8.0);
    vec3 tint = mix(color, color.gbr, uv.x);
    fragment = vec4(tint * (band + 0.15 + beat), 1.0);
    """

    static let ripples = """
    vec2 p = (uv - pointer) * vec2(resolution.x / resolution.y, 1.);
    float d = length(p);
    float v = 0.5 + 0.5 * cos(44. * d - phase * 3.);
    fragment = vec4(color * (0.25 + v * exp(-d * 2.)), 1.);
    """

    static let waves = """
    vec2 warped = uv;
    warped.x += strength * 0.025 * sin(25. * uv.y + phase);
    fragment = texture(source, warped);
    """

    static let splitRGB = """
    vec2 offset = vec2(strength * 0.02 * cos(phase), 0.);
    fragment = texture(source, uv);
    fragment.r = texture(source, uv + offset).r;
    fragment.b = texture(source, uv - offset).b;
    """

    static let desaturate = """
    fragment = texture(source, uv);
    float gray = dot(fragment.rgb, vec3(0.2126, 0.7152, 0.0722));
    fragment.rgb = mix(fragment.rgb, vec3(gray), strength);
    """

    func sample(_ time: Double) -> EditorPose {
        guard let first = keys.first else { return pose }
        if time <= first.time { return first.pose }
        for i in 1..<keys.count where time < keys[i].time {
            let start = keys[i-1], end = keys[i]
            return segment(i - 1, fraction: (time - start.time) / (end.time - start.time))
        }
        return keys.last?.pose ?? pose
    }

    func keyIndex(at time: Double) -> Int? {
        keys.firstIndex { abs($0.time - time) < 0.00001 }
    }

    mutating func setKey(_ value: EditorPose, at time: Double) {
        if let index = keyIndex(at: time) {
            keys[index].pose = value
        } else if keys.count < EditorProject.maxKeys {
            keys.append(EditorKeyframe(time: time, pose: value))
            keys.sort { $0.time < $1.time }
        }
    }

    mutating func removeKey(at index: Int) {
        let old = keys.remove(at: index)
        if keys.isEmpty { pose = old.pose }
    }

    var isValid: Bool {
        guard modelMotion == nil || (kind == .model && modelMotion?.valid == true),
              (kind == .spectrum ? spectrum?.isValid == true : spectrum == nil),
              (kind == .nowPlaying) == (mediaField != nil),
              puppet.map({ kind == .image && $0.isValid }) ?? true,
              lettering.map({ kind == .text && $0.isValid }) ?? true,
              pose.isValid, hasValidBindings, name.utf8.count <= 512, text.utf8.count <= 4_096,
              font.utf8.count <= 256, fragment.utf8.count <= 16_384,
              (0...0xFFFFFF).contains(color), (1...2_000).contains(count),
              (0.1...50).contains(size), (-5...5).contains(speed),
              (-1...1).contains(wind), (-180...180).contains(tilt), (-360...360).contains(yaw),
              (0...50).contains(glow), (0...20).contains(parallax), (0...1).contains(audio),
              (0...1).contains(strength), usesTexture || mask == nil,
              fragment.isEmpty || kind == .shader || usesTexture,
              keys.count <= EditorProject.maxKeys, Set(keys.map(\.id)).count == keys.count,
              keys.allSatisfy({ (0...1).contains($0.time) && $0.pose.isValid })
        else { return false }
        return zip(keys, keys.dropFirst()).allSatisfy { $1.time - $0.time >= 0.00001 }
    }
}

struct EditorScene: Codable, Equatable, Sendable {
    var title = "Untitled Wallpaper"
    var width = 1920
    var height = 1080
    var duration = 12.0
    var background = 0x0B1020
    var rating = "Everyone"
    /// Frontmost first, matching the layer navigator.
    var layers: [EditorLayer] = []

    static var example: Self {
        var stars = EditorLayer.make(.particles, name: "Starlight")
        stars.parallax = 4
        stars.glow = 5
        stars.pose.opacity = 0.7
        stars.setKey(stars.pose, at: 0)
        var middle = stars.pose
        middle.opacity = 0.2
        stars.setKey(middle, at: 0.5)
        stars.setKey(stars.pose, at: 1)
        return Self(title: "Northern Lights", layers: [stars, .make(.shader, name: "Aurora")])
    }
}

struct EditorAsset: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case image, video, model
    }
    let kind: Kind
    let bytes: Data
    var rig: EditorModelRig? = nil
}

struct EditorProject: Codable, Equatable, Sendable {
    static let maxLayers = 64
    static let maxKeys = 240
    static let maxMedia = 48 * 1024 * 1024
    static let maxDraft = 78 * 1024 * 1024
    static let maxTriangles = 100_000

    var version = 1
    var scene = EditorScene()
    var assets: [String: EditorAsset] = [:]

    /// A single-layer draft can be shared as a reusable preset. Include only
    /// the media used by the layer and the raw still needed by any image mask.
    func draft(for selectedID: UUID) throws -> Self {
        guard let layer = scene.layers.first(where: { $0.id == selectedID }) else { throw EditorFailure("Select a layer.") }
        var result = self
        result.scene.layers = [layer]
        result.scene.title = layer.name
        if let mask = layer.mask, mask != layer.asset {
            var source = EditorLayer.make(.image, name: "Mask")
            source.asset = mask
            source.visible = false
            result.scene.layers.append(source)
        }
        result.pruneAssets()
        try result.validate()
        return result
    }

    func addingLayers(from other: Self) throws -> Self {
        try other.validate()
        guard !other.scene.layers.isEmpty else { throw EditorFailure("This draft has no layers.") }
        var result = self
        var ids: [String:UUID] = [:]
        for (key, asset) in other.assets {
            let id = result.assets[key] == asset ? UUID(uuidString: key) ?? UUID() : UUID()
            ids[key] = id
            result.assets[id.uuidString] = asset
        }
        let copied = other.scene.layers.map { source in
            var layer = source
            layer.id = UUID()
            layer.asset = source.asset.flatMap { ids[$0.uuidString] }
            layer.mask = source.mask.flatMap { ids[$0.uuidString] }
            return layer
        }
        result.scene.layers.insert(contentsOf: copied, at: 0)
        try result.validate()
        return result
    }

    mutating func pruneAssets() {
        let ids = Set(scene.layers.compactMap { $0.asset?.uuidString })
        assets = assets.filter { ids.contains($0.key) }
        for i in scene.layers.indices {
            if let mask = scene.layers[i].mask, assets[mask.uuidString] == nil {
                scene.layers[i].mask = nil
            }
        }
    }

    func validate() throws {
        guard version == 1 else { throw EditorFailure("This file needs a different version of the editor.") }
        guard scene.title.utf8.count <= 512,
              ["Everyone", "Questionable", "Mature"].contains(scene.rating),
              (64...8192).contains(scene.width), (64...8192).contains(scene.height),
              (0...0xFFFFFF).contains(scene.background), (1...600).contains(scene.duration),
              scene.layers.count <= Self.maxLayers,
              Set(scene.layers.map(\.id)).count == scene.layers.count,
              scene.layers.allSatisfy(\.isValid) else { throw EditorFailure("The canvas, layers or timeline contain invalid values.") }
        guard scene.controlCount <= ProjectParser.maximumPropertyCount else {
            throw EditorFailure("Use at most \(ProjectParser.maximumPropertyCount - 1) layer properties per wallpaper.")
        }
        guard assets.count <= Self.maxLayers, assets.values.reduce(0, { $0 + $1.bytes.count + ($1.rig?.influences.count ?? 0) }) <= Self.maxMedia
        else { throw EditorFailure("Keep imported media under 48 MB per project.") }
        var pixels = 0
        var triangles = 0
        for layer in scene.layers {
            if let mask = layer.mask, assets[mask.uuidString]?.kind != .image {
                throw EditorFailure("The mask on “\(layer.name)” needs an image.")
            }
            if let kind = EditorAsset.Kind(rawValue: layer.kind.rawValue) {
                guard let key = layer.asset?.uuidString, let media = assets[key], media.kind == kind else {
                    throw EditorFailure("Missing or mismatched media on “\(layer.name)”.")
                }
                if let motion = layer.modelMotion {
                    guard let rig = media.rig, motion.clip == -1 || rig.clips.indices.contains(motion.clip) else { throw EditorModelRig.invalid }
                }
            } else if layer.asset != nil {
                throw EditorFailure("This layer cannot contain media.")
            }
        }
        let used = Set(scene.layers.compactMap { $0.asset?.uuidString })
        guard used == Set(assets.keys) else { throw EditorFailure("Unexpected attachments in this draft.") }
        for media in assets.values {
            guard media.rig == nil || media.kind == .model else { throw EditorModelRig.invalid }
            switch media.kind {
            case .image:
                let dimensions = try EditorMedia.imageSize(media.bytes)
                pixels += dimensions.width * dimensions.height
            case .video: try EditorMedia.validateVideo(media.bytes)
            case .model:
                try EditorMesh.validate(media.bytes)
                try media.rig?.validate(vertices: media.bytes.count / 24)
                triangles += media.bytes.count / EditorMesh.triangleBytes
            }
        }
        guard pixels <= 80_000_000, triangles <= Self.maxTriangles,
              scene.layers.filter({ $0.kind == .video }).count <= 4,
              scene.layers.filter(\.usesGPU).count <= 12 else {
            throw EditorFailure("Use at most 80 megapixels, 100,000 triangles, 4 video layers and 12 GPU layers.")
        }
    }
}

struct EditorFailure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
