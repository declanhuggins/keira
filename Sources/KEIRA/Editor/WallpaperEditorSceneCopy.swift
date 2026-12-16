import Darwin
import Foundation

/// The editor owns a snapshot for its entire lifetime. Steam can update or
/// remove the subscription immediately after open, even before the first save.
final class EditorSceneCopy: Sendable {
    private typealias Object = [String: Any]
    let directory: URL
    let scene: EditorSceneLayout
    let source: WallpaperProject
    private let entry: ScenePackageExtractor.EditableEntry
    private let manifest: Data

    init(_ project: WallpaperProject) throws {
        let scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Keira-Scene-\(UUID())", isDirectory: true)
        try Self.snapshot(project.directoryURL, to: scratch)
        do {
            let source = try ProjectParser().parse(directoryURL: scratch)
            guard project.kind == .scene, source.kind == .scene, source.canApply,
                  let path = source.sceneEntryPath, let package = source.scenePackageURL,
                  path == project.sceneEntryPath, path.lowercased() != "project.json",
                  source.entryURL != nil else { throw SceneOutputError.unsupported }
            let entry = try ScenePackageExtractor().editableEntry(named: path, in: package)
            self.entry = entry
            self.scene = try EditorSceneLayout(json: entry.json)
            self.manifest = try EditorMedia.read(scratch.appendingPathComponent("project.json"), limit: 16_777_216)
            self.directory = scratch
            self.source = source
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// Publish only complete, playable projects. Neither a manifest nor a
    /// Workshop ID can choose the destination, even when editing an earlier copy.
    func publish(_ layers: [EditorSceneLayout.Layer], title: String, into root: URL,
                 soloID: Int? = nil, freezeParallax: Bool = false) throws -> WallpaperProject {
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
        let assets = try EditorSceneAsset.validate(layers.compactMap(\.asset))
        try Self.snapshot(directory, to: stage, assets: assets)
        defer { try? fm.removeItem(at: stage) }
        guard var info = try JSONSerialization.jsonObject(with: manifest) as? Object else {
            throw SceneOutputError.unsupported
        }
        info.removeValue(forKey: "workshopid")
        info["title"] = title
        let metadata = try JSONSerialization.data(withJSONObject: info)
        guard metadata.count <= 16_777_216 else { throw SceneOutputError.unsupported }
        try metadata.write(to: stage.appendingPathComponent("project.json"), options: .atomic)
        let copy = try ProjectParser().parse(directoryURL: stage, mode: .playbackBootstrap)
        guard copy.workshopID == nil, copy.canApply, copy.sceneEntryPath == source.sceneEntryPath,
              let url = copy.scenePackageURL, let loose = copy.entryURL else { throw SceneOutputError.unsupported }
        let json = try scene.applying(layers, to: entry.json, soloID: soloID, freezeParallax: freezeParallax)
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

    private static func snapshot(_ source: URL, to destination: URL, assets: [EditorSceneAsset] = []) throws {
        let invalid = EditorFailure("The wallpaper changed or contains links, special files or too much data.")
        guard source.isFileURL, source.standardizedFileURL.path == source.resolvingSymlinksInPath().path,
              !destination.path.hasPrefix(source.path + "/") else { throw invalid }
        let root = open(source.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw invalid }
        defer { close(root) }
        let fm = FileManager.default
        var count = 0
        var remaining = WorkshopDownload.maxBytes
        func copy(_ parent: Int32, _ target: URL, depth: Int) throws {
            guard depth < 48 else { throw invalid }
            try NativeCompanionFileAccess.forEachDirectoryEntry(descriptor: parent) { name in
                try Task.checkCancellation()
                count += 1
                guard count <= 20_000 else { throw invalid }
                let item = try NativeCompanionFileAccess.inspectEntry(parentDescriptor: parent, name: name)
                // Subscription bookkeeping belongs to the download, never the local version.
                if depth == 0, name == CompanionSyncClient.markerFileName, item.kind == .regularFile { return }
                let output = target.appendingPathComponent(name)
                switch item.kind {
                case .directory:
                    let dir = try NativeCompanionFileAccess.openDirectoryEntry(
                        parentDescriptor: parent, name: name, expected: item.fingerprint)
                    defer { close(dir.descriptor) }
                    try fm.createDirectory(at: output, withIntermediateDirectories: false)
                    try copy(dir.descriptor, output, depth: depth + 1)
                case .regularFile:
                    let size = item.fingerprint.size
                    guard size >= 0, size <= remaining,
                          name.lowercased() != "project.json" || size <= 16_777_216 else { throw invalid }
                    remaining -= size
                    let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw invalid }
                    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    defer { try? input.close() }
                    var stat = stat()
                    guard fstat(fd, &stat) == 0, stat.st_nlink == 1, stat.st_mode & S_IFMT == S_IFREG,
                          NativeCompanionFileFingerprint(stat: stat) == item.fingerprint else { throw invalid }
                    // APFS clones have independent inodes and copy-on-write data.
                    if fclonefileat(fd, AT_FDCWD, output.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                        let out = open(output.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
                        guard out >= 0 else { throw invalid }
                        let writer = FileHandle(fileDescriptor: out, closeOnDealloc: true)
                        defer { try? writer.close() }
                        var left = Int(size)
                        while left > 0 {
                            try Task.checkCancellation()
                            guard let chunk = try input.read(upToCount: min(left, 1_048_576)), !chunk.isEmpty else { throw invalid }
                            try writer.write(contentsOf: chunk)
                            left -= chunk.count
                        }
                    }
                    guard chmod(output.path, 0o600) == 0,
                          try NativeCompanionFileAccess.fingerprint(descriptor: fd, expectedKind: .regularFile)
                            == item.fingerprint else { throw invalid }
                default: throw invalid
                }
            }
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try copy(root, destination, depth: 0)
            // Generated model, material and image files share the same tree
            // size and entry limits as the original Scene.
            for asset in assets {
                count += 1
                guard count <= 20_000 else { throw invalid }
                let input = open(asset.directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard input >= 0 else { throw invalid }
                defer { close(input) }
                let output = destination.appendingPathComponent(asset.directory.lastPathComponent, isDirectory: true)
                try fm.createDirectory(at: output, withIntermediateDirectories: false)
                try copy(input, output, depth: 1)
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }
}
