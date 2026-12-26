import Foundation

struct WallpaperPresetPersistence: Sendable {
    typealias Library = [String: [WallpaperPreset]]

    private static let schemaVersion = 1
    private static let maximumFileSize = 4 * 1024 * 1024

    private struct Document: Codable {
        let schemaVersion: Int
        let presets: Library
    }

    private struct SchemaHeader: Decodable {
        let schemaVersion: Int
    }

    enum Failure: LocalizedError {
        case invalidLibrary
        case oversizedLibrary
        case unsupportedSchema(Int)

        var errorDescription: String? {
            switch self {
            case .invalidLibrary: "The wallpaper presets file is invalid."
            case .oversizedLibrary: "The wallpaper presets file exceeds 4 MB."
            case .unsupportedSchema(let version): "Wallpaper presets use unsupported schema version \(version)."
            }
        }
    }

    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func load() throws -> Library {
        guard let data = try existingData() else { return [:] }
        let document = try JSONDecoder().decode(Document.self, from: data)
        try Self.validate(document.presets)
        return document.presets
    }

    func save(_ presets: Library) throws {
        try Self.validate(presets)
        _ = try existingData()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Document(schemaVersion: Self.schemaVersion, presets: presets))
        guard data.count <= Self.maximumFileSize else { throw Failure.oversizedLibrary }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: fileURL, options: [.atomic])
    }

    private func existingData() throws -> Data? {
        let values: URLResourceValues
        do {
            values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.invalidLibrary }
        guard let size = values.fileSize, size <= Self.maximumFileSize else { throw Failure.oversizedLibrary }

        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }
        let data = try reader.read(upToCount: Self.maximumFileSize + 1) ?? Data()
        guard data.count <= Self.maximumFileSize else { throw Failure.oversizedLibrary }
        let version = try JSONDecoder().decode(SchemaHeader.self, from: data).schemaVersion
        guard version == Self.schemaVersion else { throw Failure.unsupportedSchema(version) }
        return data
    }

    private static func validate(_ library: Library) throws {
        for (wallpaperID, presets) in library {
            guard !wallpaperID.isEmpty, presets.count <= WallpaperPreset.maximumPerWallpaper else {
                throw Failure.invalidLibrary
            }
            var ids = Set<UUID>()
            var names = Set<String>()
            for preset in presets {
                guard WallpaperPreset.validatedName(preset.name) == preset.name,
                      ids.insert(preset.id).inserted,
                      names.insert(WallpaperPreset.nameKey(preset.name)).inserted,
                      preset.properties.count <= ProjectParser.maximumPropertyCount,
                      preset.properties.values.allSatisfy({ WallpaperPreset.supports($0.kind) }) else {
                    throw Failure.invalidLibrary
                }
            }
        }
    }
}
