import Darwin
import Foundation

/// The transfer file carries presentation and scalar control values for one
/// preset. It does not carry a project directory, bookmarks, or resource grants.
enum WallpaperPresetExchange {
    private static let format = "com.keiraengine.wallpaper-preset"
    private static let version = 1
    static let maximumByteCount = 4 * 1024 * 1024

    private struct Document: Codable {
        let format: String
        let version: Int
        let wallpaperKind: WallpaperKind
        let workshopID: String?
        let preset: WallpaperPreset
    }

    private struct Header: Decodable {
        let format: String
        let version: Int
    }

    enum Failure: LocalizedError {
        case invalidDocument
        case unsupportedVersion(Int)
        case mismatchedWallpaper
        case oversizedDocument

        var errorDescription: String? {
            switch self {
            case .invalidDocument: "Choose a valid Keira preset JSON file."
            case .unsupportedVersion(let version): "This Keira preset uses unsupported version \(version)."
            case .mismatchedWallpaper: "This preset belongs to a different wallpaper or wallpaper format."
            case .oversizedDocument: "The preset file exceeds 4 MB."
            }
        }
    }

    static func write(_ preset: WallpaperPreset, for project: WallpaperProject, to url: URL) throws {
        try validate(preset)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Document(
            format: format, version: version, wallpaperKind: project.kind,
            workshopID: project.workshopID, preset: preset
        ))
        guard data.count <= maximumByteCount else { throw Failure.oversizedDocument }
        try data.write(to: url, options: .atomic)
    }

    static func read(from url: URL, for project: WallpaperProject) throws -> WallpaperPreset {
        let data = try readRegularFile(at: url)
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data),
              header.format == format else { throw Failure.invalidDocument }
        guard header.version == version else { throw Failure.unsupportedVersion(header.version) }
        guard let document = try? decoder.decode(Document.self, from: data) else {
            throw Failure.invalidDocument
        }
        guard document.wallpaperKind == project.kind, document.workshopID == project.workshopID else {
            throw Failure.mismatchedWallpaper
        }
        try validate(document.preset)
        var presentation = document.preset.presentation
        presentation.normalize()
        return WallpaperPreset(
            id: UUID(), name: document.preset.name, presentation: presentation,
            properties: document.preset.properties
        )
    }

    private static func validate(_ preset: WallpaperPreset) throws {
        guard WallpaperPreset.validatedName(preset.name) == preset.name,
              preset.properties.count <= ProjectParser.maximumPropertyCount,
              preset.properties.allSatisfy({ !$0.key.isEmpty && isPortable($0.value) }) else {
            throw Failure.invalidDocument
        }
    }

    private static func isPortable(_ property: WallpaperPreset.PropertyValue) -> Bool {
        switch property.kind {
        case .bool:
            switch property.value {
            case .bool: true
            case .number(let value): value.isFinite
            case .string(let value): ["true", "false", "1", "0"].contains(value.lowercased())
            default: false
            }
        case .slider:
            property.value.doubleValue?.isFinite == true
        case .color, .text:
            property.value.stringValue != nil
        case .combo:
            switch property.value {
            case .bool, .string, .null: true
            case .number(let value): value.isFinite
            default: false
            }
        default:
            false
        }
    }

    private static func readRegularFile(at url: URL) throws -> Data {
        guard url.isFileURL else { throw Failure.invalidDocument }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else { throw Failure.invalidDocument }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }

        var status = stat()
        guard Darwin.fstat(descriptor, &status) == 0,
              status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw Failure.invalidDocument
        }
        guard status.st_size <= off_t(maximumByteCount) else { throw Failure.oversizedDocument }
        let data = try file.read(upToCount: maximumByteCount + 1) ?? Data()
        guard data.count <= maximumByteCount else { throw Failure.oversizedDocument }
        return data
    }
}
