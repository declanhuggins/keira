// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation

public enum SceneInputError: LocalizedError, Equatable, Sendable {
    case unsafePath
    case missing(String)
    case unreadable
    case malformed(String)
    case unsupported(String)
    case limitExceeded(String)

    public var errorDescription: String? {
        switch self {
        case .unsafePath: "Keira rejected an unsafe scene resource path."
        case .missing(let path): "Missing scene resource \(path)."
        case .unreadable: "Keira could not read a scene resource."
        case .malformed(let kind): "The scene contains invalid \(kind) data."
        case .unsupported(let kind): "Keira does not support this \(kind)."
        case .limitExceeded(let kind): "The scene exceeds the \(kind) limit."
        }
    }
}

/// A read-only scene. Files come from the selected package, project directory
/// or an explicit local shared directory. In standalone mode Keira can supply
/// a small set of built-in layer descriptors when project resources are absent.
public final class SceneArchive: Sendable {
    static let metadataLimit = 16 * 1024 * 1024
    static let resourceLimit = 128 * 1024 * 1024

    private let project: LocalFile
    private let assets: LocalFile?
    /// Only use the standalone catalog when explicitly requested and no
    /// shared asset root was supplied. Project files always win.
    package let generateNoiseFields: Bool
    package let requiresOriginalFields: Bool
    package var hasSharedAssets: Bool { assets != nil }
    private let package: ScenePackage?
    private let entry: ResourcePath
    /// Scene defaults are part of the selected project, never the shared
    /// assets. Overrides can be cleared during playback to restore them.
    public let propertyDefaults: [String: String]
    /// These controls lose their declared type when sent as host strings.
    public let scalarControls: Set<String>

    /// Accepts a project manifest, a loose scene JSON, or a package. Projects
    /// select the package matching their entry name, including custom basenames.
    public init(manifestURL: URL, assetsURL: URL? = nil, requireOriginalFields: Bool = false,
                generateNoiseFields: Bool = false) throws {
        self.generateNoiseFields = generateNoiseFields && !requireOriginalFields && assetsURL == nil
        requiresOriginalFields = (requireOriginalFields || generateNoiseFields) && assetsURL == nil
        let directory = try LocalFile(directory: manifestURL.deletingLastPathComponent())
        let manifest = try ResourcePath(manifestURL.lastPathComponent)
        let selected: ResourcePath
        if manifest.key == "project.json" {
            struct Manifest: Decodable {
                let type: String
                let file: String?
                let general: General?
                struct General: Decodable {
                    let properties: [String: PropertyDefault]?
                }
            }
            let bytes = try directory.read(manifest, limit: Self.metadataLimit)
            let descriptor = try JSONDecoder().decode(Manifest.self, from: bytes)
            guard descriptor.type.lowercased() == "scene" else {
                throw SceneInputError.unsupported("project type")
            }
            let controls = descriptor.general?.properties ?? [:]
            guard controls.count <= 1024, controls.keys.allSatisfy({
                !$0.isEmpty && $0.utf8.count <= 256 && !$0.utf8.contains(0)
            }) else { throw SceneInputError.limitExceeded("project properties") }
            propertyDefaults = controls.compactMapValues(\.value)
            scalarControls = Set(controls.filter { $0.value.isScalarControl }.keys)
            selected = try ResourcePath(descriptor.file ?? "scene.json")
        } else {
            propertyDefaults = [:]
            scalarControls = []
            selected = manifest
        }
        let container: LocalFile?
        if selected.key.hasSuffix(".pkg") {
            container = try directory.openFile(selected)
            entry = try ResourcePath(selected.name.dropLast(4) + ".json")
        } else if selected.key.hasSuffix(".json") && selected.key != "project.json" {
            entry = selected
            if manifest.key == "project.json" {
                let sibling = try ResourcePath(selected.name.dropLast(5) + ".pkg")
                do {
                    container = try directory.openFile(sibling)
                } catch SceneInputError.missing {
                    container = nil
                }
            } else {
                container = nil
            }
        } else {
            throw SceneInputError.unsupported("scene entry")
        }
        project = directory
        package = try container.map(ScenePackage.init)
        assets = try assetsURL.map(LocalFile.init(directory:))
    }

    /// Never satisfy a missing scene entry from an unrelated shared asset.
    public func sceneData() throws -> Data {
        if let package {
            guard let bytes = try package.read(entry, limit: Self.metadataLimit) else {
                throw SceneInputError.missing(entry.name)
            }
            return bytes
        }
        return try project.read(entry, limit: Self.metadataLimit)
    }

    public func data(at relativePath: String) throws -> Data {
        let path = try ResourcePath(relativePath)
        let limit = path.key.hasSuffix(".json") ? Self.metadataLimit : Self.resourceLimit
        return try read(path, limit: limit)
    }

    /// Limit each declarative shader input before allocating a read buffer,
    /// including when the source is a range in the selected package.
    public func shaderData(at relativePath: String) throws -> Data {
        let path = try ResourcePath(relativePath)
        guard path.key.hasPrefix("shaders/"),
              path.key.hasSuffix(".frag") || path.key.hasSuffix(".vert") else {
            throw SceneInputError.unsafePath
        }
        return try read(path, limit: 32_768)
    }

    /// Return bounded local font bytes. The caller creates a private, unregistered font.
    public func fontData(at relativePath: String) throws -> Data {
        let path = try ResourcePath(relativePath)
        guard path.key.hasPrefix("fonts/"),
              path.key.hasSuffix(".ttf") || path.key.hasSuffix(".otf") else {
            throw SceneInputError.unsafePath
        }
        return try read(path, limit: 8 * 1024 * 1024)
    }

    package enum DrawingFont {
        case bytes(Data)
        case label(SceneLabelFont)
    }

    /// Make the size decision on the pinned entry itself. Large sources
    /// never become Data and cannot be handed to an unbounded font provider.
    package func drawingFont(at relativePath: String) throws -> DrawingFont {
        let path = try ResourcePath(relativePath)
        guard path.key.hasPrefix("fonts/"),
              path.key.hasSuffix(".ttf") || path.key.hasSuffix(".otf") else {
            throw SceneInputError.unsafePath
        }
        let (file, bounds) = try mediaRange(path)
        if bounds.count <= SceneLabelFont.limit {
            return .bytes(try file.bytes(in: bounds, limit: SceneLabelFont.limit))
        }
        guard path.key.hasSuffix(".ttf") else { throw SceneInputError.limitExceeded("resource size") }
        let prefetched = package?.prefetchedBytes(for: path) ?? 0
        return .label(try SceneLabelFont(file: file, bounds: bounds, prefetched: prefetched))
    }

    func read(_ path: ResourcePath, limit: Int) throws -> Data {
        if let bytes = try package?.read(path, limit: limit) {
            return bytes
        }
        do {
            return try project.read(path, limit: limit)
        } catch SceneInputError.missing {
            if let assets { return try assets.read(path, limit: limit) }
            guard let data = try SceneUtilityLayer.descriptor(for: path.key) else {
                throw SceneInputError.missing(path.name)
            }
            guard data.count <= limit else { throw SceneInputError.limitExceeded("resource size") }
            return data
        }
    }

    /// Preserve package precedence and pinned, no-follow descriptors.
    private func mediaRange(_ path: ResourcePath) throws -> (LocalFile, Range<Int>) {
        if let entry = package?.mediaRange(path) { return entry }
        let file: LocalFile
        do { file = try project.openFile(path) }
        catch SceneInputError.missing {
            guard let assets else { throw SceneInputError.missing(path.name) }
            file = try assets.openFile(path)
        }
        return (file, 0..<file.size)
    }

    public func streamedSound(at relativePath: String) throws -> SceneAudioSlice {
        func open(_ path: ResourcePath) throws -> SceneAudioSlice {
            let (file, bounds) = try mediaRange(path)
            return try SceneAudioSlice(file: file, bounds: bounds)
        }
        let path = try ResourcePath(relativePath)
        do { return try open(path) }
        catch SceneInputError.missing where !path.key.hasPrefix("sounds/") {
            return try open(ResourcePath("sounds/" + path.name))
        }
    }

    /// Static-only access. Animation requires the timing data in texture(at:).
    public func image(at relativePath: String) throws -> CGImage {
        let texture = try texture(at: relativePath)
        guard texture.frames.isEmpty, let image = texture.images.first else {
            throw SceneInputError.unsupported("animated texture in a static image slot")
        }
        return image
    }

    /// Accepts an image model, a simple material, a texture name, or a raster file.
    /// Only the first pass's base texture is followed. No shader or script is run.
    public func texture(at relativePath: String) throws -> SceneTextureFrames {
        guard case let .texture(frames) = try visual(at: relativePath) else {
            throw SceneInputError.unsupported("video in an image slot")
        }
        return frames
    }

    /// Suggested linear resolution reduction for large packed scenes.
    public func suggestedTextureDivisor(for decodedBytes: Int) -> Int {
        package?.textureDivisor(for: decodedBytes) ?? 1
    }

    /// Without the package's texture inventory, native base resolution
    /// is still appropriate, but there is no estimate for optional levels.
    package func canReserveMipBytes(_ bytes: Int, within budget: Int) -> Bool {
        guard bytes > 0, bytes < budget, let package else { return false }
        return package.textureDivisor(for: budget - bytes) == 1
    }

    /// Resolve a single asset once. Movies remain bounded, local bytes and are
    /// never handed to the media framework as a caller-supplied URL.
    public func visual(at relativePath: String, decodedByteLimit: Int = 128 * 1024 * 1024,
                       preferredDivisor: Int = 1, maximumDimension: Int = 16_384,
                       additionalMipLimit: Int = 0) throws -> SceneVisual {
        guard (1...16_384).contains(maximumDimension) else { throw SceneInputError.unsupported("texture dimension") }
        guard decodedByteLimit > 0 else { throw SceneInputError.limitExceeded("decoded texture memory") }
        guard [1, 2, 4].contains(preferredDivisor) else { throw SceneInputError.unsupported("texture scale") }
        var path = try ResourcePath(relativePath)
        for _ in 0..<2 where path.key.hasSuffix(".json") {
            let bytes = try data(at: path.name)
            guard bytes.count <= 1_048_576 else { throw SceneInputError.limitExceeded("material size") }
            path = try JSONDecoder().decode(ImageReference.self, from: bytes).path
        }
        guard !path.key.hasSuffix(".json") else {
            throw SceneInputError.unsupported("nested material")
        }
        let extensions = ["tex", "png", "jpg", "jpeg", "webp", "gif", "apng", "mp4", "m4v", "mov"]
        let explicit = extensions.contains { path.key.hasSuffix("." + $0) }
        var names = [path.name]
        if !path.key.hasPrefix("materials/") {
            names.insert("materials/" + path.name, at: explicit ? 1 : 0)
        }
        // A texture identifier may retain its original file extension, even
        // ".tex". Only try the compiled variant after both exact paths miss.
        let candidates = explicit ? names + names.reversed().map { $0 + ".tex" }
            : names.flatMap { name in extensions.map { name + "." + $0 } }
        for candidate in candidates {
            let entry: (LocalFile, Range<Int>)
            do {
                entry = try mediaRange(ResourcePath(candidate))
            } catch SceneInputError.missing {
                continue
            }
            let (file, bounds) = entry
            if bounds.count > Self.resourceLimit {
                return try .streamedVideo(SceneMovieSlice(file: file, bounds: bounds))
            }
            let bytes = try file.bytes(in: bounds, limit: Self.resourceLimit)
            return try SceneTexture.decode(bytes, budget: min(decodedByteLimit, 384 * 1024 * 1024),
                                           preferredDivisor: preferredDivisor, maximumDimension: maximumDimension,
                                           additionalMipLimit: additionalMipLimit)
        }
        if assets == nil, let frames = try SceneUtilityTexture.resolve(
            path.key, budget: decodedByteLimit, maximumDimension: maximumDimension, generateNoiseFields: generateNoiseFields
        ) {
            return .texture(frames)
        }
        if assets == nil, let image = StandaloneParticle.image(
            path.key, budget: decodedByteLimit, maximumDimension: maximumDimension
        ) {
            return .texture(SceneTextureFrames(images: [image], frames: [], texFormat: 0,
                                               repeatsAtEdges: false,
                                               logicalSize: CGSize(width: image.width, height: image.height)))
        }
        if generateNoiseFields, let frames = ScenePatternAtlas.resolve(
            path.key, budget: decodedByteLimit, maximumDimension: maximumDimension
        ) {
            return .texture(frames)
        }
        if requiresOriginalFields {
            // These optional inputs otherwise take approximate shader paths.
            // Only check after trying all package and loose file variants.
            switch path.key {
            case "util/clouds_256", "util/noise", "util/perlin_256", "util/uniform_256",
                 "gradient/gradient_iridescent", "gradient/gradient_ferro_fluid",
                 "pattern/voronoi", "pattern/voronoi_local", "particle/halo_6":
                throw SharedFieldError(path: path.name)
            default: break
            }
        }
        throw SceneInputError.missing(path.name)
    }
}

/// Distinct from a normal lookup miss, which optional effects recover from.
package struct SharedFieldError: LocalizedError {
    package let path: String
    package init(path: String) { self.path = path }
    package var errorDescription: String? { SceneInputError.missing(path).errorDescription }
}

/// Keep scalar defaults in the host's wire format. Controls such as headers
/// and separators do not bind a value. Do not turn arbitrary JSON into code.
private struct PropertyDefault: Decodable {
    private enum Key: CodingKey { case value, type }
    let value: String?
    private(set) var isScalarControl = false

    init(from decoder: Decoder) throws {
        guard let fields = try? decoder.container(keyedBy: Key.self) else { value = nil; return }
        if let type = try? fields.decode(String.self, forKey: .type) {
            isScalarControl = ["slider", "bool"].contains(type.lowercased())
        }
        if let string = try? fields.decode(String.self, forKey: .value) {
            guard string.utf8.count <= 4096, !string.utf8.contains(0) else {
                throw SceneInputError.limitExceeded("property default")
            }
            value = string
        } else if let flag = try? fields.decode(Bool.self, forKey: .value) {
            value = flag ? "true" : "false"
        } else if let scalar = try? fields.decode(Double.self, forKey: .value), scalar.isFinite {
            value = Int64(exactly: scalar).map(String.init) ?? String(scalar)
        } else {
            value = nil
        }
    }
}

/// Only decode the selected fields. A material may have many more passes and
/// texture slots, each potentially carrying unrelated data.
private struct ImageReference: Decodable {
    let path: ResourcePath

    private enum Field: CodingKey { case material, passes, textures }

    init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: Field.self)
        if let material = try object.decodeIfPresent(String.self, forKey: .material) {
            path = try ResourcePath(material)
            return
        }
        var passes = try object.nestedUnkeyedContainer(forKey: .passes)
        let first = try passes.nestedContainer(keyedBy: Field.self)
        var textures = try first.nestedUnkeyedContainer(forKey: .textures)
        path = try ResourcePath(textures.decode(String.self))
    }
}
