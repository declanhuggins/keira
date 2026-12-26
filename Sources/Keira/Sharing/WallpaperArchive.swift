import Darwin
import Foundation

struct WallpaperShareItem: Sendable {
    let project: WallpaperProject
    var values: [String: JSONValue] = [:]
    var presentation: WallpaperPresentation?
    var presets: [WallpaperPreset] = []

    /// Only an explicit local setting may authorize an external image. Never
    /// resolve a path from an incoming manifest or preset against this Mac.
    var selectedFiles: [String: String] {
        var files = [String: String]()
        for property in project.properties where [.file, .directory, .texture].contains(property.kind) {
            if let path = values[property.id]?.stringValue, !path.isEmpty { files[property.id] = path }
        }
        return files
    }

    var baseName: String {
        let safe = project.title.unicodeScalars.prefix(55).filter {
            CharacterSet.alphanumerics.contains($0) || " -_()".unicodeScalars.contains($0)
        }
        let name = String(String.UnicodeScalarView(safe)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Wallpaper" : name
    }
}

struct WallpaperArchive {
    static let directoryPrefix = "Shared-"

    // Library refresh normally renders a few newly discovered Scenes in the
    // background. Opening a file must not trigger even offscreen playback.
    static func isManagedCopy(_ project: WallpaperProject) -> Bool {
        let directory = project.directoryURL
        return directory.lastPathComponent.hasPrefix(directoryPrefix) &&
            directory.deletingLastPathComponent().lastPathComponent == "ImportedWallpapers"
    }

    struct Settings: Codable, Sendable {
        static let name = "KeiraSettings.json"
        var current: WallpaperPreset
        var presets: [WallpaperPreset]

        func validate() throws {
            guard presets.count <= WallpaperPreset.maximumPerWallpaper,
                  Set(presets.map { WallpaperPreset.nameKey($0.name) }).count == presets.count,
                  Set(presets.map(\.id)).count == presets.count else { throw WallpaperZIP.invalid }
            for preset in presets + [current] { try WallpaperPresetExchange.validate(preset) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let bytes = try encoder.encode(self)
            guard bytes.count <= WallpaperPresetExchange.maximumByteCount else { throw WallpaperZIP.invalid }
            try WallpaperAssets.checkText(String(decoding: bytes, as: UTF8.self), name: Self.name)
        }
    }

    struct Export: Sendable {
        let file: URL
        let names: [String]
        let notes: [String]
    }

    struct Installed: Sendable {
        let project: WallpaperProject
        let settings: Settings?
        let notes: [String]
    }

    static func temporaryFolder(in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let temp = parent.resolvingSymlinksInPath().appendingPathComponent("KeiraShare-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return temp
    }

    static func export(_ item: WallpaperShareItem, to url: URL, approvedFiles: Set<String> = []) async throws -> Export {
        let project = item.project
        guard project.sourceHint != .macOS, project.entryURL?.isFileURL != false else {
            throw SharingFailure("For \(project.title), choose the same item in the recipient’s macOS wallpaper library. Apple catalog media requires the matching system download.")
        }
        let stage = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: stage) }
        let assets = WallpaperAssets(root: stage, source: project.directoryURL)
        let manifest = try assets.include("project.json", maximum: 16_777_216)
        var root = try readManifest(manifest)
        if root["title"] == nil { root["title"] = .string(project.title) }
        if let id = project.workshopID { root["workshopid"] = .string(id) }
        let selected = item.selectedFiles
        if !selected.isEmpty {
            var general = root["general"]?.objectValue ?? [:]
            var properties = general["properties"]?.objectValue ?? [:]
            for (id, path) in selected {
                let ext = WallpaperAssets.ext(path)
                guard project.kind == .web, path.hasPrefix("/"), approvedFiles.contains(path),
                      ["jpg", "jpeg", "png", "gif", "webp"].contains(ext),
                      var definition = properties[id]?.objectValue, definition["type"]?.stringValue == "file" else {
                    throw SharingFailure("Reset the local file or folder for \(id), or select a supported Web image and approve its inclusion.")
                }
                let name = "preset-\(UUID()).\(ext)"
                try assets.image(name, from: URL(fileURLWithPath: path))
                definition["value"] = .string(name)
                properties[id] = .object(definition)
            }
            general["properties"] = .object(properties)
            root["general"] = .object(general)
        }
        try writeManifest(root, to: manifest)
        let staged = try await validate(root, assets: assets)
        guard staged.kind == project.kind, staged.workshopID == project.workshopID,
              staged.entryURL?.lastPathComponent == project.entryURL?.lastPathComponent,
              staged.previewURL?.lastPathComponent == project.previewURL?.lastPathComponent else {
            throw SharingFailure("The wallpaper changed. Refresh the library and try again.")
        }
        var names = assets.names
        var notes = assets.notes
        if project.workshopID != nil || root["keiraSourceWorkshopID"] != nil {
            notes.insert("Include Workshop files only if the creator permits redistribution. Otherwise use Copy → Workshop Link.")
        }
        let active = WallpaperPreset.capture(named: "Current", presentation: item.presentation ?? .inheriting(scale: .fill),
                                              definitions: staged.properties, overrides: item.values)
        let changes = active.applyingProperties(to: staged.properties, currentOverrides: [:])
        if !item.presets.isEmpty || !changes.isEmpty || item.presentation != nil {
            let settings = Settings(current: active, presets: item.presets)
            try settings.validate()
            try JSONEncoder().encode(settings).write(to: stage.appendingPathComponent(Settings.name), options: .withoutOverwriting)
            names.append(Settings.name)
            notes.insert("Includes portable settings and \(item.presets.count) saved presets. Check any custom text before sharing.")
        }
        // Count implicit parent directories too, using the recipient's limits.
        try WorkshopDownload.validateTree(stage)
        try Task.checkCancellation()
        try WallpaperZIP.write(root: stage, names: names, to: url)
        return Export(file: url, names: names.sorted(), notes: notes.sorted())
    }

    static func install(_ archive: URL, paths: KeiraFileSystemPaths) async throws -> Installed {
        let fm = FileManager.default
        let work = paths.applicationSupportRoot.appendingPathComponent("DownloadStaging", isDirectory: true)
        try WorkshopDownload.prepareDirectory(work)
        let stage = try temporaryFolder(in: work)
        defer { try? fm.removeItem(at: stage) }
        try WallpaperZIP.extract(archive, into: stage)
        let manifest = stage.appendingPathComponent("project.json")
        var root = try readManifest(manifest)
        let assets = WallpaperAssets(root: stage)
        let parsed = try await validate(root, assets: assets)
        var settings: Settings?
        if assets.exists(Settings.name) {
            let url = try assets.include(Settings.name, maximum: WallpaperPresetExchange.maximumByteCount)
            let saved = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: url))
            try saved.validate()
            settings = saved
        }
        // Keep credit, but an imported copy must never impersonate a Steam
        // subscription, receive its updates, or inherit its grants or selection.
        if let id = parsed.workshopID {
            root["keiraSourceWorkshopID"] = .string(id)
            root.removeValue(forKey: "workshopid")
            try writeManifest(root, to: manifest)
        }
        try WorkshopDownload.validateTree(stage)
        try WorkshopDownload.prepareDirectory(paths.importedWallpapersRoot)
        let destination = paths.importedWallpapersRoot.appendingPathComponent(Self.directoryPrefix + UUID().uuidString, isDirectory: true)
        try Task.checkCancellation()
        guard renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            let project = try ProjectParser().parse(directoryURL: destination, mode: .playbackBootstrap)
            return Installed(project: project, settings: settings, notes: assets.notes.sorted())
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    private static func readManifest(_ url: URL) throws -> [String: JSONValue] {
        let root = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: url))
        for key in ["dependency", "dependencies"] {
            if let value = root[key], ![.null, .array([]), .string("")].contains(value) {
                let ids = ([value] + (value.arrayValue ?? [])).compactMap { $0.stringValue ?? $0.intValue.map(String.init) }
                throw SharingFailure("Download the complete base wallpaper and its Workshop dependencies \(ids.prefix(8).joined(separator: ", ")) through Steam before sharing.")
            }
        }
        if let visibility = root["visibility"], visibility != .number(0), visibility != .string("0"),
           visibility.stringValue?.lowercased() != "public" {
            throw SharingFailure("This Workshop project has restricted visibility. Use its Workshop link and Steam access instead.")
        }
        return root
    }

    private static func writeManifest(_ root: [String: JSONValue], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(root)
        guard data.count <= 16_777_216 else { throw WallpaperZIP.invalid }
        try data.write(to: url, options: .atomic)
    }

    private static func validate(_ root: [String: JSONValue], assets: WallpaperAssets) async throws -> WallpaperProject {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        try WallpaperAssets.checkText(String(decoding: try encoder.encode(root), as: UTF8.self), name: "project.json")
        let project = try ProjectParser().parse(directoryURL: assets.root, mode: .playbackBootstrap)
        guard project.kind.isNativelyRenderable else { throw SharingFailure("Application and unknown wallpaper projects are blocked.") }
        func relative(_ value: String) throws -> String {
            let name = value.replacingOccurrences(of: "\\", with: "/")
            let path = name.hasPrefix("./") ? String(name.dropFirst(2)) : name
            try WallpaperAssets.validateName(path)
            return path
        }
        if let preview = root["preview"]?.stringValue, !preview.isEmpty { try assets.image(relative(preview)) }
        for property in project.properties where [.file, .texture, .image, .directory].contains(property.kind) {
            guard let value = property.value?.stringValue, !value.isEmpty else { continue }
            let name = try relative(value)
            guard property.kind != .directory, WallpaperAssets.media.contains(WallpaperAssets.ext(name)) else {
                throw SharingFailure("Replace the nonportable \(property.id) property with a project asset.")
            }
            try assets.include(name)
        }
        if let declared = root["file"], declared.stringValue == nil { throw WallpaperZIP.invalid }
        let file = try relative(root["file"]?.stringValue ?? (project.kind == .scene ? "scene.json" : ""))
        switch project.kind {
        case .image: try assets.image(file)
        case .video:
            let ext = WallpaperAssets.ext(file)
            guard LocalVideoImport.extensions.contains(ext) || ext == "wmv" else { throw LocalVideoError.invalid }
            let movie = try assets.include(file)
            let handle = try LocalVideoPlayback.openMovie(movie)
            try handle.close()
            if LocalVideoPlayback.Container(extension: ext) == nil {
                guard await LocalVideoPlayback.nativeDuration(movie) != nil else { throw LocalVideoError.invalid }
            }
        case .web: try assets.webProject(file)
        case .scene: try assets.sceneProject(file)
        default: throw WallpaperZIP.invalid
        }
        guard project.canApply else { throw SharingFailure("The selected project entry is missing or unsafe.") }
        return project
    }
}
