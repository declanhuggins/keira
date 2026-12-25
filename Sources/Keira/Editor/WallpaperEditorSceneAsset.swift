import Foundation
import CoreGraphics

/// Both Scene providers resolve loose resources relative to the project. Keep
/// the normalized image in a private directory so previews can clone it and
/// undo/redo never needs to reopen a user-selected file.
final class EditorSceneAsset: Sendable, Equatable {
    let name: String
    let thumbnail: CGImage?
    let size: CGSize
    let directory: URL
    let particleComponents: EditorParticleComponents?
    private let particleRecipe: String?
    var particle: EditorSceneParticleTemplate? { particleComponents?.texture }
    private let byteCount: Int

    var object: [String: Any] {
        if let particle, let particleRecipe {
            return ["particle": "\(directory.lastPathComponent)/system.json",
                    "keiraparticles": particleRecipe, "instanceoverride": ["colorn": particle.tint]]
        }
        return ["image": "\(directory.lastPathComponent)/model.json",
                "size": "\(Int(size.width)) \(Int(size.height))"]
    }

    static func normalizedImage(at url: URL) throws -> Data {
        let image = try EditorMedia.importImage(EditorMedia.read(url, limit: EditorProject.maxMedia))
        guard image.count <= EditorProject.maxMedia else { throw Self.limit }
        return image
    }

    // The unversioned genericimage2 pass ignores authored layer tint.
    static func imagePass(texture: String) -> [String: Any] {
        ["shader": "genericimage2", "combos": ["VERSION": 2], "blending": "translucent", "textures": [texture]]
    }

    init(url: URL) throws {
        particleComponents = nil
        particleRecipe = nil
        let image = try Self.normalizedImage(at: url)
        let dimensions = try EditorMedia.imageSize(image)
        thumbnail = EditorSceneStill.thumbnail(image)
        byteCount = image.count
        name = String(url.deletingPathExtension().lastPathComponent.prefix(90))
        size = CGSize(width: dimensions.width, height: dimensions.height)

        let fm = FileManager.default
        let folder = "keira-image-" + UUID().uuidString.lowercased()
        directory = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(folder, isDirectory: true)
        let filename = image.starts(with: [0xff, 0xd8]) ? "image.jpg" : "image.png"
        let model = ["material": "\(folder)/material.json"]
        let pass = Self.imagePass(texture: "\(folder)/\(filename)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try image.write(to: directory.appendingPathComponent(filename), options: .withoutOverwriting)
            try JSONSerialization.data(withJSONObject: model)
                .write(to: directory.appendingPathComponent("model.json"), options: .withoutOverwriting)
            try JSONSerialization.data(withJSONObject: ["passes": [pass]])
                .write(to: directory.appendingPathComponent("material.json"), options: .withoutOverwriting)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    init(mask bytes: Data) throws {
        let dimensions = try EditorMedia.imageSize(bytes)
        guard bytes.count <= EditorProject.maxMedia, bytes.starts(with: [137, 80, 78, 71]),
              dimensions.width <= 2048, dimensions.height <= 2048 else { throw Self.limit }
        size = CGSize(width: dimensions.width, height: dimensions.height)
        byteCount = bytes.count
        name = "Mask"
        particleComponents = nil
        particleRecipe = nil
        thumbnail = nil
        let fm = FileManager.default
        directory = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("keira-mask-" + UUID().uuidString.lowercased(), isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try bytes.write(to: directory.appendingPathComponent("mask.png"), options: .withoutOverwriting)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    convenience init(particle preset: EditorSceneParticleTemplate, canvas: CGSize) throws {
        try self.init(components: preset.components(canvas: canvas))
    }

    init(components: EditorParticleComponents) throws {
        thumbnail = nil
        particleComponents = components
        particleRecipe = try components.encoded()
        let preset = components.texture
        name = preset.rawValue
        size = CGSize(width: preset == .rain ? 8 : 48, height: 48)
        let fm = FileManager.default
        let folder = "keira-particles-" + UUID().uuidString.lowercased()
        directory = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(folder, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            byteCount = try components.write(to: directory)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func == (lhs: EditorSceneAsset, rhs: EditorSceneAsset) -> Bool { lhs === rhs }

    private static let limit = EditorFailure("Keep added images, masks and particle systems within 64 assets, 48 MB and 80 megapixels.")

    /// Duplicating a layer references the same immutable texture.
    @discardableResult
    static func validate(_ assets: [EditorSceneAsset]) throws -> [EditorSceneAsset] {
        var seen = Set<ObjectIdentifier>()
        let unique = assets.filter { seen.insert(ObjectIdentifier($0)).inserted }
        guard unique.count <= EditorProject.maxLayers,
              unique.reduce(0, { $0 + $1.byteCount }) <= EditorProject.maxMedia,
              unique.reduce(0, { $0 + $1.size.width * $1.size.height }) <= 80_000_000 else { throw limit }
        return unique
    }
}
