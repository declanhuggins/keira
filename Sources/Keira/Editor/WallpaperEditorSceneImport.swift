import Foundation

/// Read-only conversion of loose project sources. No package extraction, scene
/// process, shader, script, remote resource or external material library runs.
struct EditorSceneImport: Sendable {
    var project: EditorProject
    var skipped: Int
    private typealias Object = [String:Any]
    private static let malformed = EditorFailure("Choose a local image, video or loose 2D scene project.json.")
    private static let unsupported = EditorFailure("No editable layers were found. Use loose PNG or JPEG textures and static text.")

    static func load(_ url: URL) throws -> Self {
        guard url.lastPathComponent.lowercased() == "project.json" else { throw malformed }
        let manifest = try object(EditorMedia.read(url, limit: 1_048_576))
        guard let type = (manifest["type"] as? String)?.lowercased(),
              let entry = manifest["file"] as? String else { throw malformed }
        var scene = EditorScene()
        if let title = manifest["title"] as? String { scene.title = title }
        if let rating = manifest["contentrating"] as? String,
           let normalized = ["Everyone", "Questionable", "Mature"].first(where: { $0.lowercased() == rating.lowercased() }) {
            scene.rating = normalized
        }
        if type == "image" || type == "video" {
            let value = try EditorMedia.adding(url, to: EditorProject(scene: scene))
            return Self(project: value, skipped: 0)
        }
        guard type == "scene", entry.lowercased().hasSuffix(".json") else { throw malformed }
        let root = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard root >= 0 else { throw malformed }
        defer { close(root) }
        let source = try object(read(entry, in: root, limit: 4_194_304))
        guard let general = source["general"] as? Object,
              let projection = general["orthogonalprojection"] as? Object,
              let w = projection["width"] as? Int, let h = projection["height"] as? Int,
              (64...8192).contains(w), (64...8192).contains(h),
              let objects = source["objects"] as? [Object], objects.count <= EditorProject.maxLayers else { throw malformed }
        scene.width = w
        scene.height = h
        scene.background = rgb(general["clearcolor"]) ?? scene.background
        var result = EditorProject(scene: scene)
        var remaining = EditorProject.maxMedia
        for item in objects {
            if item["parent"] != nil { continue }
            var layer: EditorLayer
            if let text = value(item["text"]) as? String, text.utf8.count <= 4096 {
                layer = .make(.text)
                layer.text = text
                layer.color = rgb(item["color"]) ?? layer.color
            } else if let ref = value(item["image"]) as? String,
                      let bytes = try? image(ref, in: root, limit: remaining) {
                remaining -= bytes.count
                let id = UUID()
                result.assets[id.uuidString] = EditorAsset(kind: .image, bytes: bytes)
                layer = .make(.image)
                layer.asset = id
                let pixels = try EditorMedia.imageSize(bytes)
                layer.pose.width = Double(pixels.width) * 100 / Double(w)
                layer.pose.height = Double(pixels.height) * 100 / Double(h)
            } else { continue }
            if let name = item["name"] as? String, name.utf8.count <= 512 { layer.name = name }
            if let visible = value(item["visible"]) as? Bool { layer.visible = visible }
            if let opacity = value(item["alpha"]) as? Double { layer.pose.opacity = opacity }
            let size = vector(item["size"])
            let scale = vector(item["scale"])
            let origin = vector(item["origin"])
            if size.count >= 2 {
                layer.pose.width = size[0] * 100 / Double(w)
                layer.pose.height = size[1] * 100 / Double(h)
            }
            if scale.count >= 2 {
                layer.pose.width *= scale[0]
                layer.pose.height *= scale[1]
            }
            if origin.count >= 2 {
                layer.pose.x = origin[0] * 100 / Double(w)
                layer.pose.y = 100 - origin[1] * 100 / Double(h)
            }
            if layer.isValid { result.scene.layers.insert(layer, at: 0) }
        }
        result.pruneAssets()
        guard !result.scene.layers.isEmpty else { throw unsupported }
        try result.validate()
        return Self(project: result, skipped: objects.count - result.scene.layers.count)
    }

    private static func value(_ input: Any?) -> Any? { (input as? Object)?["value"] ?? input }
    private static func vector(_ input: Any?) -> [Double] {
        if let text = value(input) as? String, text.utf8.count < 256 {
            return text.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
        }
        return value(input) as? [Double] ?? []
    }

    private static func rgb(_ input: Any?) -> Int? {
        let channels = vector(input).prefix(3)
        guard channels.count == 3, channels.allSatisfy({ (0...1).contains($0) }) else { return nil }
        return channels.reduce(0) { ($0 << 8) | Int(($1 * 255).rounded()) }
    }

    private static func object(_ data: Data) throws -> Object {
        guard let object = try JSONSerialization.jsonObject(with: data) as? Object else { throw malformed }
        return object
    }

    /// Resolve the model → material → first base texture chain if loose
    /// authoring sources accompany the project. Packed .tex is not interpreted.
    private static func image(_ path: String, in root: Int32, limit: Int) throws -> Data {
        let source: String
        if path.lowercased().hasSuffix(".json") {
            let model = try object(read(path, in: root, limit: 131_072))
            guard let name = model["material"] as? String, name.lowercased().hasSuffix(".json") else { throw malformed }
            let material = try object(read(name, in: root, limit: 131_072))
            guard let pass = (material["passes"] as? [Object])?.first,
                  let texture = (pass["textures"] as? [String])?.first else { throw malformed }
            source = texture.hasPrefix("materials/") ? texture : "materials/" + texture
        } else { source = path }
        let ext = (source as NSString).pathExtension.lowercased()
        guard ext.isEmpty || ["jpg","jpeg","png","heic","tif","tiff","webp"].contains(ext) else { throw unsupported }
        for name in ext.isEmpty ? [source+".png", source+".jpg", source+".jpeg"] : [source] {
            if let data = try? read(name, in: root, limit: limit) {
                let bytes = try EditorMedia.importImage(data)
                guard bytes.count <= limit else { throw unsupported }
                return bytes
            }
        }
        throw unsupported
    }

    /// Resolve each component relative to a pinned directory descriptor. A
    /// symlink swap cannot redirect a nested texture to another directory.
    private static func read(_ path: String, in root: Int32, limit: Int) throws -> Data {
        guard !path.isEmpty, path.utf8.count <= 1024, limit > 0,
              path.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:%").union(.controlCharacters)) == nil else {
            throw malformed
        }
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count <= 12, let name = pieces.last,
              pieces.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }) else { throw malformed }
        var parent = root
        defer { if parent != root { close(parent) } }
        for component in pieces.dropLast() {
            let next = openat(parent, String(component), O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { throw malformed }
            if parent != root { close(parent) }
            parent = next
        }
        let fd = openat(parent, String(name), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        return try EditorMedia.readFileAndClose(fd, limit: limit)
    }
}

extension WallpaperProject {
    var supportsEditorCopy: Bool {
        guard sourceHint != .macOS else { return false }
        switch kind {
        case .scene, .image: return true
        case .video: return ["mp4", "m4v"].contains(entryURL?.pathExtension.lowercased() ?? "")
        case .web: return entryURL.map(EditorWebProject.isHTML) == true
        default: return false
        }
    }
}

enum EditorWallpaperImport: Sendable {
    case web(EditorWebProject)
    case packed(EditorSceneCopy)
    case draft(EditorSceneImport)

    static func load(_ wallpaper: WallpaperProject?, manifest: URL? = nil) throws -> Self {
        if let wallpaper, !wallpaper.supportsEditorCopy { throw SceneOutputError.unsupported }
        guard let folder = wallpaper?.directoryURL ?? manifest?.deletingLastPathComponent(),
              folder.isFileURL, folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().path
        else { throw SceneOutputError.unsupported }
        let url = folder.appendingPathComponent("project.json")
        if let wallpaper, wallpaper.kind == .image || wallpaper.kind == .video,
           let media = wallpaper.entryURL, !FileManager.default.fileExists(atPath: url.path) {
            var value = try EditorMedia.adding(media, to: EditorProject())
            value.scene.title = wallpaper.title
            value.scene.rating = wallpaper.contentRating.title
            return try draftCopy(value)
        }
        _ = try EditorMedia.read(url, limit: 16_777_216)
        let project = try ProjectParser().parse(directoryURL: folder, mode: .playbackBootstrap)
        guard project.supportsEditorCopy, wallpaper == nil || wallpaper?.kind == project.kind else {
            throw SceneOutputError.unsupported
        }
        if project.kind == .scene, let package = project.scenePackageURL,
           FileManager.default.fileExists(atPath: package.path) {
            return .packed(try EditorSceneCopy(project))
        }
        if project.kind == .web {
            let draft = folder.appendingPathComponent("Source.keira")
            if FileManager.default.fileExists(atPath: draft.path) { return try draftCopy(EditorFiles.load(draft)) }
            return .web(try EditorWebProject(source: url))
        }
        var result = try EditorSceneImport.load(url)
        if project.contentRating.isRestrictedMatureContent { result.project.scene.rating = project.contentRating.title }
        return try draftCopy(result.project, skipped: result.skipped)
    }

    private static func draftCopy(_ value: EditorProject, skipped: Int = 0) throws -> Self {
        var copy = value
        copy.scene.title = String(value.scene.title.prefix(100)) + " — Edit"
        try copy.validate()
        return .draft(EditorSceneImport(project: copy, skipped: skipped))
    }
}
