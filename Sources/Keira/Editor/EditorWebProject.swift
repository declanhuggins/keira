import Darwin
import Foundation

/// An immutable copy of the user's folder. Editors keep changed source buffers
/// separately. A preview can only read a complete, validated generation.
final class EditorWebProject: Sendable {
    typealias Changes = [String: String]
    static let fileLimit = 2 * 1_048_576
    static let bufferLimit = 16 * 1_048_576
    static let manifest = "project.json"
    private static let extensions = ["html", "htm", "css", "js", "mjs", "json", "svg", "glsl", "frag", "vert", "txt"]
    private static let invalid = EditorFailure("Choose a Web project with a local HTML entry in its own folder.")
    private static var fm: FileManager { .default }

    /// Kept in memory only, never written into the snapshot or export.
    let sourceURL: URL?
    let directory: URL
    let sources: [String]
    let files: [String]
    let entry: String
    let title: String

    private static func scratch() -> URL {
        fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Keira-Web-\(UUID())", isDirectory: true)
    }

    /// A nil source creates the built-in, dependency-free example.
    init(source: URL? = nil) throws {
        sourceURL = source
        let root = Self.scratch()
        var paths = [String]()
        do {
            if let source {
                guard source.isFileURL else { throw Self.invalid }
                let html = Self.isHTML(source)
                guard html || source.lastPathComponent == Self.manifest else { throw Self.invalid }
                paths = try EditorProjectSnapshot.snapshot(source.deletingLastPathComponent(), to: root, web: true)
                if html && !Self.fm.fileExists(atPath: root.appendingPathComponent(Self.manifest).path) {
                    let manifest = ["title": source.deletingPathExtension().lastPathComponent, "type": "web",
                                    "file": source.lastPathComponent, "contentrating": "Everyone"]
                    try Self.json(manifest).write(to: root.appendingPathComponent(Self.manifest), options: .withoutOverwriting)
                    paths.append(Self.manifest)
                }
            } else {
                try Self.fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                for (name, text) in EditorWebStarter.files {
                    try Data(text.utf8).write(to: root.appendingPathComponent(name), options: .withoutOverwriting)
                    paths.append(name)
                }
            }
            let project = try Self.validate(root)
            guard let url = project.entryURL else { throw Self.invalid }
            let path = String(url.path.dropFirst(root.path.count + 1))
            if let source, Self.isHTML(source), path != source.lastPathComponent {
                throw EditorFailure("This folder’s project.json points to another page. Import that manifest or use a separate folder.")
            }
            guard !paths.contains(where: { $0.lowercased() == "source.keira" }) else {
                throw EditorFailure("Open this visual draft through Import Wallpaper Project instead.")
            }
            files = paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            sources = files.filter { Self.extensions.contains(($0 as NSString).pathExtension.lowercased()) }
            guard sources.contains(path), sources.contains(Self.manifest) else { throw Self.invalid }
            entry = path
            title = project.title
            directory = root
        } catch {
            try? Self.fm.removeItem(at: root)
            throw error
        }
    }

    deinit { try? Self.fm.removeItem(at: directory) }

    static func isHTML(_ url: URL) -> Bool { ["html", "htm"].contains(url.pathExtension.lowercased()) }

    private static func validate(_ root: URL) throws -> WallpaperProject {
        _ = try EditorMedia.read(root.appendingPathComponent(manifest), limit: 16_777_216)
        let item = try ProjectParser().parse(directoryURL: root, mode: .playbackBootstrap)
        guard item.kind == .web, item.canApply, let url = item.entryURL, isHTML(url) else { throw invalid }
        return item
    }

    func read(_ name: String) throws -> String {
        guard sources.contains(name) else { throw Self.invalid }
        let url = directory.appendingPathComponent(name)
        if try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == 0 { return "" }
        guard let text = String(data: try EditorMedia.read(url, limit: Self.fileLimit), encoding: .utf8) else {
            throw EditorFailure("Only UTF-8 sources up to 2 MiB can be edited. Other files are preserved.")
        }
        return text
    }

    static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Reload on explicit request only. Revalidate the whole folder, including
    /// new assets and links, and reject concurrent changes to any local buffer.
    func refreshed(keeping changes: Changes) throws -> EditorWebProject {
        guard let sourceURL else { throw Self.invalid }
        let next = try EditorWebProject(source: sourceURL)
        for (name, text) in changes {
            guard let incoming = try? next.read(name), incoming == text || incoming == (try? read(name)) else {
                throw EditorFailure("“\(name)” also changed on disk. Export your edits separately before reopening the folder.")
            }
        }
        return next
    }

    func preview(_ changes: Changes) throws -> EditorWebPreview {
        let root = Self.scratch()
        return try EditorWebPreview(project: write(changes, to: root, poster: nil))
    }

    func export(_ changes: Changes, into parent: URL, poster: Data? = nil) throws -> URL {
        guard parent.isFileURL, parent.standardizedFileURL.path == parent.resolvingSymlinksInPath().path,
              try parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw Self.invalid }
        let stage = parent.appendingPathComponent(".keira-web-\(UUID())", isDirectory: true)
        let item = try write(changes, to: stage, poster: poster)
        defer { try? Self.fm.removeItem(at: stage) }
        let safe = item.title.unicodeScalars.prefix(50).filter {
            CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0)
        }
        let name = String(String.UnicodeScalarView(safe)).trimmingCharacters(in: .whitespaces)
        let base = name.isEmpty || name.allSatisfy(\.isNumber) ? "Web Wallpaper" : name
        for index in 1...1_000 {
            let output = parent.appendingPathComponent(index == 1 ? base : "\(base) \(index)", isDirectory: true)
            if renamex_np(stage.path, output.path, UInt32(RENAME_EXCL)) == 0 { return output }
            if errno != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        throw EditorFailure("Choose another export folder.")
    }

    private func write(_ changes: Changes, to root: URL, poster: Data?) throws -> WallpaperProject {
        let allowed = Set(sources)
        guard changes.keys.allSatisfy(allowed.contains),
              changes.values.allSatisfy({ $0.utf8.count <= Self.fileLimit }),
              changes.values.reduce(0, { $0 + $1.utf8.count }) <= Self.bufferLimit else {
            throw EditorFailure("Keep edited sources within 2 MiB each and 16 MiB total.")
        }
        try EditorProjectSnapshot.snapshot(directory, to: root, web: true)
        do {
            for (name, text) in changes {
                try Data(text.utf8).write(to: root.appendingPathComponent(name), options: .atomic)
            }
            let url = root.appendingPathComponent(Self.manifest)
            let data = try EditorMedia.read(url, limit: 16_777_216)
            guard var info = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Self.invalid }
            let title = info["title"] as? String ?? self.title
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  title.utf8.count <= 512 else { throw EditorFailure("Give project.json a title up to 512 bytes long.") }
            info["title"] = title
            info.removeValue(forKey: "workshopid")
            if let poster {
                _ = try EditorMedia.imageSize(poster)
                let name = "preview-\(UUID()).png"
                try poster.write(to: root.appendingPathComponent(name), options: .withoutOverwriting)
                info["preview"] = name
            }
            try Self.json(info).write(to: url, options: .atomic)
            let project = try Self.validate(root)
            guard project.workshopID == nil else { throw Self.invalid }
            return project
        } catch {
            try? Self.fm.removeItem(at: root)
            throw error
        }
    }
}

final class EditorWebPreview: Sendable {
    let project: WallpaperProject
    fileprivate init(project: WallpaperProject) { self.project = project }
    deinit { try? FileManager.default.removeItem(at: project.directoryURL) }
}
