import Foundation

struct WallpaperPresentationPersistence: Sendable {
    static let schemaVersion = 1

    private struct Document: Codable {
        let schemaVersion: Int
        let values: [String: WallpaperPresentation]
    }

    let fileURL: URL
    let fallbackFileURL: URL?

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let paths = KEIRAFileSystemPaths(homeDirectory: homeDirectory)
        fileURL = paths.applicationSupportRoot
            .appendingPathComponent("wallpaper-presentation.json", isDirectory: false)
        fallbackFileURL = nil
    }

    init(fileURL: URL, fallbackFileURL: URL? = nil) {
        self.fileURL = fileURL
        self.fallbackFileURL = fallbackFileURL
    }

    func load() throws -> [String: WallpaperPresentation] {
        let sourceURL: URL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            sourceURL = fileURL
        } else if let fallbackFileURL,
                  FileManager.default.fileExists(atPath: fallbackFileURL.path) {
            sourceURL = fallbackFileURL
        } else {
            return [:]
        }

        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: sourceURL))
        guard document.schemaVersion == Self.schemaVersion else { return [:] }
        return document.values.mapValues { value in
            var normalized = value
            normalized.normalize()
            return normalized
        }
    }

    func save(_ values: [String: WallpaperPresentation]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let document = Document(schemaVersion: Self.schemaVersion, values: values)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(document).write(to: fileURL, options: [.atomic])
    }
}
