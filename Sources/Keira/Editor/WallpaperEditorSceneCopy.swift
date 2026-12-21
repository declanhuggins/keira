import Darwin
import CoreImage
import Foundation

/// The editor owns a snapshot for its entire lifetime. Steam can update or
/// remove the subscription immediately after open, even before the first save.
final class EditorSceneCopy: Sendable {
    private typealias Object = [String: Any]
    let directory: URL
    let scene: EditorSceneLayout
    let source: WallpaperProject
    let isNewScene: Bool
    private let entry: ScenePackageExtractor.EditableEntry
    private let manifest: Data

    convenience init(_ project: WallpaperProject) throws {
        guard project.kind == .scene, let path = project.sceneEntryPath else { throw SceneOutputError.unsupported }
        try self.init(entryPath: path, isNewScene: false) { try EditorProjectSnapshot.snapshot(project.directoryURL, to: $0) }
    }

    convenience init(title: String, width: Int, height: Int, background: Int, imageURL: URL? = nil) throws {
        try self.init(entryPath: "scene.json", isNewScene: true) { scratch in
            try EditorSceneTemplate.write(title: title, width: width, height: height, background: background,
                                          imageURL: imageURL, to: scratch)
        }
    }

    private init(entryPath: String, isNewScene: Bool, prepare: (URL) throws -> Void) throws {
        let scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Keira-Scene-\(UUID())", isDirectory: true)
        try prepare(scratch)
        do {
            let source = try ProjectParser().parse(directoryURL: scratch)
            guard source.kind == .scene, source.canApply,
                  let path = source.sceneEntryPath, let package = source.scenePackageURL,
                  path == entryPath, path.lowercased() != "project.json",
                  source.entryURL != nil else { throw SceneOutputError.unsupported }
            let entry = try ScenePackageExtractor().editableEntry(named: path, in: package)
            self.entry = entry
            self.scene = try EditorSceneLayout(json: entry.json)
            self.manifest = try EditorMedia.read(scratch.appendingPathComponent("project.json"), limit: 16_777_216)
            self.directory = scratch
            self.source = source
            self.isNewScene = isNewScene
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// Publish only complete, playable projects. Neither a manifest nor a
    /// Workshop ID can choose the destination, even when editing an earlier copy.
    func publish(_ layers: [EditorSceneLayout.Layer], title: String, into root: URL,
                 soloID: Int? = nil, freezeParallax: Bool = false,
                 options: EditorSceneOptions? = nil, poster: CIImage? = nil) throws -> WallpaperProject {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 512, root.isFileURL else {
            throw EditorFailure("Give your copy a title up to 512 bytes long.")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard root.standardizedFileURL.path == root.resolvingSymlinksInPath().path else {
            throw EditorFailure("Choose a local folder without links.")
        }
        let stage = root.appendingPathComponent(".keira-edit-\(UUID())", isDirectory: true)
        let output = root.appendingPathComponent("Scene-\(UUID())", isDirectory: true)
        let assets = try EditorSceneAsset.validate(layers.flatMap(\.projectAssets))
        try EditorProjectSnapshot.snapshot(directory, to: stage, assets: assets)
        defer { try? fm.removeItem(at: stage) }
        guard var info = try JSONSerialization.jsonObject(with: manifest) as? Object else {
            throw SceneOutputError.unsupported
        }
        info.removeValue(forKey: "workshopid")
        info["title"] = title
        let controls = try EditorSceneControls.Plan(original: scene.layers, layers: layers, manifest: &info)
        let metadata = try JSONSerialization.data(withJSONObject: info)
        guard metadata.count <= 16_777_216 else { throw SceneOutputError.unsupported }
        try metadata.write(to: stage.appendingPathComponent("project.json"), options: .atomic)
        if isNewScene, soloID == nil, let poster, let image = EditorSceneTemplate.thumbnail(poster) {
            try image.write(to: stage.appendingPathComponent("preview.jpg"), options: .atomic)
        }
        let copy = try ProjectParser().parse(directoryURL: stage, mode: .playbackBootstrap)
        guard copy.workshopID == nil, copy.canApply, copy.sceneEntryPath == source.sceneEntryPath,
              let url = copy.scenePackageURL, let loose = copy.entryURL else { throw SceneOutputError.unsupported }
        let json = try scene.applying(layers, to: entry.json, soloID: soloID, freezeParallax: freezeParallax,
                                      options: options, controls: controls)
        // Never rewrite the subscription or extract textures. Patch just the JSON
        // pointer and length on a fresh clone. All other offsets stay valid.
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: entry.payloadOffset)
        try file.seek(toOffset: entry.payloadOffset)
        try file.write(contentsOf: json)
        try file.seek(toOffset: entry.tableOffset)
        try file.write(contentsOf: [entry.relativeOffset.littleEndian, UInt32(json.count).littleEndian]
            .withUnsafeBytes { Data($0) })
        try file.synchronize()
        if fm.fileExists(atPath: loose.path) { try json.write(to: loose, options: .atomic) }
        guard renamex_np(stage.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return try ProjectParser().parse(directoryURL: output)
    }
}
