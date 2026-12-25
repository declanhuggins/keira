import Foundation

/// Published presets contain a "dependency" (the base Workshop item) and
/// "preset" values, often with no entry point. Resolve exactly one trusted
/// Workshop ID in private staging. Never mount another library project.
struct WorkshopPreset {
    let id: String
    private let directory: URL
    private let kind: WallpaperKind
    private let manifest: [String: JSONValue]
    private let values: [String: JSONValue]

    static func inspect(_ directory: URL, id: String, kind: WallpaperKind) throws -> WorkshopPreset? {
        let root = try readManifest(directory)
        guard root["dependencies"] == nil || root["dependencies"] == .array([]) else {
            throw WorkshopDownloadError.dependency
        }
        guard let dependency = root["dependency"], dependency != .null, dependency != .string("") else { return nil }
        let baseID: String
        switch dependency {
        case .string(let id): baseID = id
        case .number(let value) where value > 0 && value < 9_007_199_254_740_992 && value.rounded() == value:
            baseID = String(UInt64(value))
        default: throw WorkshopDownloadError.dependency
        }
        guard
              WorkshopLinks(baseID) != nil, baseID != id,
              let values = root["preset"]?.objectValue, values.count <= ProjectParser.maximumPropertyCount,
              root["type"] == nil || root["type"]?.stringValue?.lowercased() == "preset"
                  || WallpaperKind(projectType: root["type"]?.stringValue) == kind,
              [.scene, .web, .video].contains(kind),
              directory.lastPathComponent == id, WorkshopLinks(id) != nil
        else { throw WorkshopDownloadError.dependency }
        try WorkshopDownload.validateTree(directory)
        let project = try ProjectParser().parse(directoryURL: directory, mode: .playbackBootstrap)
        guard project.workshopID == id else { throw WorkshopDownloadError.invalid }
        return WorkshopPreset(id: baseID, directory: directory, kind: kind, manifest: root, values: values)
    }

    private static func readManifest(_ directory: URL) throws -> [String: JSONValue] {
        let url = directory.appendingPathComponent("project.json")
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else { throw WorkshopDownloadError.invalid }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.referenceCount] as? NSNumber)?.intValue == 1,
              let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0, size <= 16 * 1024 * 1024
        else { throw WorkshopDownloadError.invalid }
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: url))
    }

    func accepts(_ item: SteamWorkshopItem, showsMatureContent: Bool) -> Bool {
        item.id == id && WorkshopDownload.supports(item)
            && item.isVisible(showsMatureContent: showsMatureContent)
            && WallpaperKind(projectType: item.wallpaperType) == kind
    }

    func materialize() throws {
        let fm = FileManager.default
        let work = directory.deletingLastPathComponent()
        let base = work.appendingPathComponent(id, isDirectory: true)
        try WorkshopDownload.validateTree(base)
        var root = try Self.readManifest(base)
        let project = try ProjectParser().parse(directoryURL: base, mode: .playbackBootstrap)
        guard try Self.inspect(base, id: id, kind: kind) == nil,
              project.workshopID == id, project.kind == kind, project.canApply,
              var general = root["general"]?.objectValue,
              var properties = general["properties"]?.objectValue
        else { throw WorkshopDownloadError.dependency }

        // No executable code, property definitions or paths from the preset
        // can replace the corresponding definitions in the base wallpaper.
        var images = [String: JSONValue]()
        func importImage(_ path: String) throws -> JSONValue {
            let path = path.replacingOccurrences(of: "\\", with: "/")
            if let existing = images[path] { return existing }
            let name = try moveImage(path, to: base)
            images[path] = name
            return name
        }
        for (key, value) in values {
            try Task.checkCancellation()
            guard var property = properties[key]?.objectValue else { continue }
            let type = WallpaperPropertyKind(rawValue: property["type"]?.stringValue ?? "")
            switch (type, value) {
            case (.bool, .bool), (.slider, .number), (.color, .string), (.text, .string),
                 (.combo, .string), (.combo, .number), (.combo, .bool):
                property["value"] = value
            case (.file, .string(let path)) where !path.isEmpty:
                property["value"] = try importImage(path)
            default: continue
            }
            properties[key] = .object(property)
        }
        general["properties"] = .object(properties)
        root["general"] = .object(general)
        root["workshopid"] = .string(directory.lastPathComponent)
        for key in ["title", "description", "tags"] where manifest[key] != nil { root[key] = manifest[key] }
        let presetRating = WallpaperContentRating(projectValue: manifest["contentrating"]?.stringValue)
        if project.contentRating != .everyone || presetRating != .everyone { root["contentrating"] = .string("Mature") }
        if let path = manifest["preview"]?.stringValue, !path.isEmpty {
            root["preview"] = try importImage(path)
        }
        let data = try JSONEncoder().encode(root)
        guard data.count <= 16 * 1024 * 1024 else { throw WorkshopDownloadError.tooLarge }
        try data.write(to: base.appendingPathComponent("project.json"), options: .atomic)
        try fm.moveItem(at: directory, to: work.appendingPathComponent("preset"))
        try fm.moveItem(at: base, to: directory)
    }

    private static let imageExtensions = ["png", "jpg", "jpeg", "gif", "webp"]

    private func moveImage(_ path: String, to base: URL) throws -> JSONValue {
        let components = path.components(separatedBy: "/")
        guard components.count < 48, !path.contains("\0"), !path.contains(":"),
              components.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { throw WorkshopDownloadError.invalid }
        let source = directory.appendingPathComponent(path)
        let ext = source.pathExtension.lowercased()
        guard Self.imageExtensions.contains(ext),
              source.resolvingSymlinksInPath().path == source.path,
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw WorkshopDownloadError.invalid }
        let name = "preset-\(UUID().uuidString).\(ext)"
        try FileManager.default.moveItem(at: source, to: base.appendingPathComponent(name))
        return .string(name)
    }

    /// Resolve *after* WebKit staging. A preset image is already in the read
    /// root. Never treat it as permission to import a user-selected file.
    static func imageOverrides(_ properties: [WallpaperProperty], in root: URL) -> [String: JSONValue] {
        var result = [String: JSONValue]()
        let directory = root.standardizedFileURL.resolvingSymlinksInPath()
        for property in properties.prefix(ProjectParser.maximumPropertyCount) where property.kind == .file {
            guard let name = property.value?.stringValue, name.utf8.count <= 48,
                  let ext = name.split(separator: ".").last.map(String.init), imageExtensions.contains(ext),
                  let uuid = UUID(uuidString: String(name.dropFirst(7).dropLast(ext.count + 1))),
                  name == "preset-\(uuid.uuidString).\(ext)" else { continue }
            let url = directory.appendingPathComponent(name)
            guard url.resolvingSymlinksInPath().path == url.path,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else { continue }
            result[property.id] = .string(url.path)
        }
        return result
    }
}
