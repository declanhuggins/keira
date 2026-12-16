import Foundation
import Darwin

enum EditorFiles {
    static func load(_ url: URL) throws -> EditorProject {
        let data = try EditorMedia.read(url, limit: EditorProject.maxDraft)
        let project = try JSONDecoder().decode(EditorProject.self, from: data)
        try project.validate()
        return project
    }

    static func encode(_ project: EditorProject) throws -> Data {
        try project.validate()
        let data = try JSONEncoder().encode(project)
        guard data.count <= EditorProject.maxDraft else { throw EditorFailure("Draft exceeds the 78 MB file limit.") }
        return data
    }

    static func save(_ project: EditorProject, at url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "keira" else {
            throw EditorFailure("Save the draft as a .keira file.")
        }
        var info = stat()
        if lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFREG {
            throw EditorFailure("Choose a regular file, not a folder or a link.")
        }
        try encode(project).write(to: url, options: .atomic)
    }

    static func export(_ project: EditorProject, preview: Data?, into parent: URL) throws -> URL {
        let scene = project.scene
        let title = scene.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard parent.isFileURL, !title.isEmpty, !scene.layers.isEmpty,
              (try parent.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey])).isDirectory == true,
              try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw EditorFailure("Choose a local folder, name your wallpaper and add a layer.")
        }
        let draft = try encode(project)
        let staging = parent.appendingPathComponent(".keira-export-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        try draft.write(to: staging.appendingPathComponent("Source.keira"))
        try EditorPlayer.html(project).write(to: staging.appendingPathComponent("index.html"), atomically: false, encoding: .utf8)
        var properties: [String: Any] = [
            "motion": ["type": "slider", "text": "Animation speed", "value": 1, "min": 0,
                       "max": 3, "step": 0.05, "precision": 2, "order": 0]
        ]
        for (i, layer) in scene.layers.enumerated() where layer.exposesVisibility {
            let id = "layer" + layer.id.uuidString.replacingOccurrences(of: "-", with: "")
            properties[id] = ["type": "bool", "value": layer.visible, "text": layer.name, "order": i+1]
        }
        var manifest: [String: Any] = [
            "title": title, "type": "web", "version": 1, "file": "index.html", "contentrating": scene.rating,
            "general": ["properties": properties, "supportsaudioprocessing": scene.layers.contains { $0.audio > 0 }]
        ]
        if let preview {
            _ = try EditorMedia.imageSize(preview)
            try preview.write(to: staging.appendingPathComponent("preview.jpg"))
            manifest["preview"] = "preview.jpg"
        }
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted,.sortedKeys])
            .write(to: staging.appendingPathComponent("project.json"))
        let chars = title.unicodeScalars.prefix(50).filter {
            CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0)
        }
        let name = String(String.UnicodeScalarView(chars)).trimmingCharacters(in: .whitespaces)
        let base = name.isEmpty || Int(name) != nil ? "Keira Wallpaper" : name
        // Atomic publication must never overwrite an existing project or symlink.
        for index in 1...1_000 {
            let output = parent.appendingPathComponent(index == 1 ? base : "\(base) \(index)", isDirectory: true)
            if renamex_np(staging.path, output.path, UInt32(RENAME_EXCL)) == 0 { return output }
            if errno != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        throw EditorFailure("Choose a different wallpaper name.")
    }
}
