import Foundation
import ImageIO

/// Build a private snapshot from references, never by recursively archiving the
/// directory around project.json. Use the same checks on an extracted project.
final class WallpaperAssets {
    static let images: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "heif", "tif", "tiff", "bmp", "apng"]
    static let media = images.union(LocalVideoImport.extensions).union(["mp3", "wav", "ogg", "m4a", "flac", "aac"])
    static let web = media.union(["html", "htm", "css", "js", "mjs", "json", "svg", "wasm", "woff", "woff2", "otf", "ttf", "ico", "glb", "gltf", "bin", "webmanifest"])
    static let scene = media.union(["json", "tex", "mdl", "obj", "vtx", "vtf", "ttf", "otf", "vert", "frag", "glsl", "h", "js", "bin", "fbx", "vmd", "bsp", "gifscene"])
    static let sceneNotice = "Scene playback requires the recipient’s own Wallpaper Engine shared assets in Settings → Scene Wallpapers and opt-in Scene playback."
    let root: URL
    private let source: URL
    private let exporting: Bool
    private(set) var names = [String]()
    private(set) var notes = Set<String>()
    private var bytes = 0
    private var scanned = 0
    private var included = Set<String>()

    init(root: URL, source: URL? = nil) {
        self.root = root
        self.source = source ?? root
        exporting = source != nil
    }

    static func validateName(_ name: String) throws {
        try WallpaperZIP.checkPath(name)
        let key = name.lowercased()
        let privateNames = ["password", "credentials", "secrets", "apikey", "api_key", "privatekey", "access_token",
                            "cookies", "keychain", "loginusers", "steamapps", "node_modules"]
        guard !privateNames.contains(where: key.contains),
              !["exe", "app", "dylib", "so", "dll", "bat", "cmd", "ps1", "sh", "command", "lnk", "url",
                "scpt", "mobileconfig", "pem", "key", "p12", "vdf"].contains(ext(name)) else {
            throw SharingFailure("Remove private or executable content from the project before sharing.")
        }
    }

    static func ext(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    static func checkText(_ text: String, name: String) throws {
        let pattern = #"(?i)(?:file:/{1,3}|/(?:users|home|volumes|private/var|private/tmp|tmp|var/folders)/|[a-z]:[\\/]+users[\\/]|~/|-----BEGIN [A-Z ]*PRIVATE KEY|(?:api[_-]?key|access[_-]?token|password|authorization|account[_-]?(?:id|name)|login[_-]?name|session[_-]?(?:id|key|token)|client[_-]?secret|steamid|refresh[_-]?token|secret|token)["']?\s*[:=]\s*["']?[^"'\s,}]{3,}|https?://[^/\s"']+:[^/\s"']+@)"#
        let unescaped = text.replacingOccurrences(of: #"\/"#, with: "/")
        guard unescaped.range(of: pattern, options: .regularExpression) == nil else {
            throw SharingFailure("Check \(name) for a personal path or credential. Remove it before sharing.")
        }
    }

    @discardableResult
    func include(_ name: String, from external: URL? = nil, maximum: Int = WallpaperZIP.maxBytes) throws -> URL {
        try Task.checkCancellation()
        try Self.validateName(name)
        let target = root.appendingPathComponent(name)
        guard included.insert(name).inserted else { return target }
        let url = external ?? source.appendingPathComponent(name)
        let (input, size) = try WallpaperZIP.readFile(url)
        defer { try? input.close() }
        bytes += size
        guard names.count < WallpaperZIP.limit, size <= maximum, bytes <= WallpaperZIP.maxBytes else { throw WallpaperZIP.invalid }
        guard size > 0 else { throw SharingFailure("The project file \(name) is empty.") }
        if exporting {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let out = try WallpaperZIP.createFile(target)
            defer { try? out.close() }
            _ = try WallpaperZIP.copy(input, count: size, to: out)
            try out.close()
        }
        names.append(name)
        return target
    }

    func exists(_ name: String) -> Bool {
        var info = stat()
        return lstat(source.appendingPathComponent(name).path, &info) == 0
    }

    func image(_ name: String, from external: URL? = nil) throws {
        guard Self.images.contains(Self.ext(name)) else { throw SharingFailure("Unsupported image or preview \(name).") }
        let url = try include(name, from: external)
        guard let image = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(image) > 0 else {
            throw SharingFailure("Cannot read \(name) as an image.")
        }
    }

    private func text(_ name: String, limit: Int = 16_777_216) throws -> String {
        let url = try include(name, maximum: limit)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size <= limit, size <= 100_000_000 - scanned else { throw WallpaperZIP.invalid }
        scanned += size
        guard let value = String(data: try Data(contentsOf: url), encoding: .utf8) else {
            throw SharingFailure("Save \(name) as UTF-8 before sharing.")
        }
        try Self.checkText(value, name: name)
        return value
    }

    func webProject(_ entry: String) throws {
        guard ["htm", "html"].contains(Self.ext(entry)) else { throw SharingFailure("A Web wallpaper needs a local HTML entry.") }
        var queue = [entry]
        var seen = Set<String>()
        let scriptPattern = #"(?i)(?:["'\x60])([^"'\x60\r\n<>]{1,1024}\.[a-z0-9]{2,12}(?:[?#][^"'\x60\r\n<>]{0,256})?)["'\x60]|(?:url\(\s*|(?:src|poster|href)\s*=\s*)([^\s"')<>]{1,1024})"#
        let matcher = try NSRegularExpression(pattern: scriptPattern)
        var referenceCount = 0
        while let name = queue.popLast() {
            try Task.checkCancellation()
            guard seen.insert(name).inserted else { continue }
            let ext = Self.ext(name)
            guard Self.web.contains(ext) else { throw SharingFailure("Unsupported Web asset \(name).") }
            guard ["html", "htm", "js", "mjs", "css", "json", "svg", "webmanifest"].contains(ext) else {
                try include(name)
                continue
            }
            let code = try text(name, limit: EditorProject.maxDraft + 1_048_576)
            // Editor exports embed the exact Scene and assets in the player.
            // A draft beside an unrelated HTML page isn't a project dependency.
            if name == entry, exists("Source.keira"),
               let start = code.range(of: #"<script type="application/json" id="draft">"#)?.upperBound,
               let end = code.range(of: "</script>", range: start..<code.endIndex)?.lowerBound {
                struct PlayerSource: Decodable {
                    let scene: EditorScene
                    let assets: [String: EditorAsset]
                }
                let player = try JSONDecoder().decode(PlayerSource.self, from: Data(code[start..<end].utf8))
                let url = try include("Source.keira", maximum: EditorProject.maxDraft)
                let draft = try EditorFiles.load(url)
                guard draft.scene == player.scene, draft.assets == player.assets else {
                    throw SharingFailure("Source.keira differs from the Web player. Export the draft again in the editor.")
                }
                if exporting {
                    // Re-encode only the validated fields, dropping any foreign metadata.
                    let data = try EditorFiles.encode(draft)
                    try data.write(to: url, options: .atomic)
                    notes.insert("Includes the editable Source.keira draft and its embedded media.")
                }
            }
            if code.contains("https://") || code.contains("http://") {
                notes.insert("Online resources stay online. Keira’s normal Web network restrictions still apply.")
            }
            let parent = ["js", "mjs", "json"].contains(ext) ? entry : name
            let range = NSRange(code.startIndex..., in: code)
            var failure: Error?
            matcher.enumerateMatches(in: code, range: range) { match, _, stop in
                guard let match, let r = Range(match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1), in: code) else { return }
                do {
                    referenceCount += 1
                    guard referenceCount <= 50_000 else { throw WallpaperZIP.invalid }
                    let raw = String(code[r].prefix { $0 != "?" && $0 != "#" })
                    guard !raw.hasPrefix("//"), !raw.contains(":"), !raw.hasPrefix("data:"),
                          Self.web.contains(Self.ext(raw)) else { return }
                    guard !raw.contains("$" + "{"), !raw.hasPrefix("/"), let decoded = raw.removingPercentEncoding else {
                        throw SharingFailure("Make the Web path \(raw) project-relative before sharing.")
                    }
                    // ES module specifiers resolve against their importing module.
                    // Classic script URLs (e.g. fetch) are document-relative.
                    let module = ["js", "mjs"].contains(ext) && ["js", "mjs"].contains(Self.ext(decoded)) &&
                        (decoded.hasPrefix("./") || decoded.hasPrefix("../"))
                    var parts = (module ? name : parent).split(separator: "/").dropLast().map(String.init)
                    for piece in decoded.split(separator: "/") where piece != "." {
                        if piece == ".." {
                            guard parts.popLast() != nil else { throw WallpaperZIP.invalid }
                        } else { parts.append(String(piece)) }
                    }
                    let asset = parts.joined(separator: "/")
                    try Self.validateName(asset)
                    queue.append(asset)
                } catch { failure = error; stop.pointee = true }
            }
            if let failure { throw failure }
        }
        if exporting {
            notes.insert("Review the Web files. Code can construct paths at runtime. If any required file is missing from this list, cancel and use literal project-relative paths.")
        }
    }

    func sceneProject(_ selected: String) throws {
        let entry = (selected as NSString).deletingPathExtension + ".json"
        let package = (selected as NSString).deletingPathExtension + ".pkg"
        guard ["json", "pkg"].contains(Self.ext(selected)), entry.lowercased() != "project.json" else {
            throw SharingFailure("A Scene needs a matching JSON entry or package.")
        }
        try Self.validateName(selected)
        var packed = Set<String>()
        var metadata = [String: Data]()
        if exists(package) || Self.ext(selected) == "pkg" {
            let url = try include(package)
            try ScenePackageExtractor().inspectForSharing(url) { name, data in
                try Self.validateName(name)
                let key = name.lowercased()
                guard packed.insert(key).inserted else { throw WallpaperZIP.invalid }
                if let data {
                    try Self.checkText(String(decoding: data, as: UTF8.self), name: name)
                    metadata[key] = data
                }
            }
            guard packed.contains(entry.lowercased()) else { throw SharingFailure("Missing \(entry) inside \(package).") }
        }
        notes.insert(Self.sceneNotice)
        if exporting {
            notes.insert("Review project files, including any external Scene assets. Script-generated paths cannot be verified. Cancel if a required file is absent.")
        }
        var queue = [entry]
        var seen = Set<String>()
        var references = 0
        while let path = queue.popLast() {
            try Task.checkCancellation()
            let key = path.lowercased()
            guard seen.insert(key).inserted else { continue }
            try Self.validateName(path)
            let ext = Self.ext(path)
            guard Self.scene.contains(ext) else { throw SharingFailure("Unsupported Scene asset \(path).") }
            if !packed.contains(key) {
                if !exists(path), ["effects/", "models/util/", "materials/util/", "particles/presets/", "shaders/common/"].contains(where: key.hasPrefix) {
                    notes.insert("Requires shared Scene asset \(path).")
                    continue
                }
                try include(path)
            }
            if !packed.contains(key), ["js", "frag", "vert", "glsl", "h"].contains(ext) {
                _ = try text(path)
            }
            guard ext == "json" else { continue }
            let data: Data
            if let bytes = metadata[key] { data = bytes }
            else { data = Data(try text(path).utf8) }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  path != entry || object["objects"] is [Any] else { throw SharingFailure("Invalid Scene JSON in \(path).") }
            func inspect(_ value: Any, field: String, depth: Int) throws {
                guard depth <= 96 else { throw WallpaperZIP.invalid }
                if let fields = value as? [String: Any] {
                    for (name, child) in fields { try inspect(child, field: name.lowercased(), depth: depth + 1) }
                } else if let array = value as? [Any] {
                    for child in array { try inspect(child, field: field, depth: depth + 1) }
                } else if let string = value as? String, !string.isEmpty {
                    let ref = string.replacingOccurrences(of: "\\", with: "/")
                    guard !["name", "text", "description", "script", "label"].contains(field),
                          !ref.hasPrefix("_rt_"), !ref.hasPrefix("_alias_") else { return }
                    references += 1
                    guard references <= 100_000 else { throw WallpaperZIP.invalid }
                    if ["texture", "textures"].contains(field), Self.ext(ref).isEmpty {
                        queue.append("materials/" + ref + ".tex")
                    } else if field == "shader" {
                        try Self.validateName(ref)
                        for suffix in [".frag", ".vert"] {
                            let name = "shaders/" + ref + suffix
                            if exists(name) || packed.contains(name.lowercased()) { queue.append(name) }
                        }
                    } else if Self.scene.contains(Self.ext(ref)) {
                        queue.append(ref)
                    }
                }
            }
            try inspect(object, field: "", depth: 0)
        }
    }
}
