import Foundation

/// Both Scene providers resolve loose resources relative to the project. Keep
/// the normalized image in a private directory so previews can clone it and
/// undo/redo never needs to reopen a user-selected file.
final class EditorSceneAsset: Sendable, Equatable {
    let name: String
    let size: CGSize
    let directory: URL
    private let byteCount: Int

    var object: [String: Any] {
        ["image": "\(directory.lastPathComponent)/model.json",
         "size": "\(Int(size.width)) \(Int(size.height))"]
    }

    init(url: URL) throws {
        let image = try EditorMedia.importImage(EditorMedia.read(url, limit: EditorProject.maxMedia))
        guard image.count <= EditorProject.maxMedia else { throw Self.limit }
        let dimensions = try EditorMedia.imageSize(image)
        byteCount = image.count
        name = String(url.deletingPathExtension().lastPathComponent.prefix(90))
        size = CGSize(width: dimensions.width, height: dimensions.height)

        let fm = FileManager.default
        let folder = "keira-image-" + UUID().uuidString.lowercased()
        directory = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(folder, isDirectory: true)
        let filename = image.starts(with: [0xff, 0xd8]) ? "image.jpg" : "image.png"
        let model = ["material": "\(folder)/material.json"]
        let pass: [String: Any] = ["shader": "genericimage2", "blending": "translucent",
                                   "textures": ["\(folder)/\(filename)"]]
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

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func == (lhs: EditorSceneAsset, rhs: EditorSceneAsset) -> Bool { lhs === rhs }

    private static let limit = EditorFailure("Keep added images within 64 files, 48 MB and 80 megapixels.")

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
