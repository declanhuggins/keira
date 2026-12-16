import Foundation

/// Durable, project-ID-based hidden wallpaper state independent of the
/// current library scan. Missing IDs are retained so a hidden removable or
/// Steam library item stays hidden when it returns.
struct WallpaperHiddenPersistence: Sendable {
    static let schemaVersion = 1

    private struct Document: Codable {
        let schemaVersion: Int
        let projectIDs: [String]
    }

    let fileURL: URL
    let fallbackFileURL: URL?

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let paths = KEIRAFileSystemPaths(homeDirectory: homeDirectory)
        fileURL = paths.applicationSupportRoot
            .appendingPathComponent("hidden-wallpapers.json", isDirectory: false)
        fallbackFileURL = nil
    }

    init(fileURL: URL, fallbackFileURL: URL? = nil) {
        self.fileURL = fileURL
        self.fallbackFileURL = fallbackFileURL
    }

    func load() throws -> Set<String> {
        let sourceURL: URL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            sourceURL = fileURL
        } else if let fallbackFileURL,
                  FileManager.default.fileExists(atPath: fallbackFileURL.path) {
            sourceURL = fallbackFileURL
        } else {
            return []
        }

        let document = try JSONDecoder().decode(
            Document.self,
            from: Data(contentsOf: sourceURL)
        )
        guard document.schemaVersion == Self.schemaVersion else { return [] }
        return Set(document.projectIDs.filter { !$0.isEmpty })
    }

    func save(_ projectIDs: Set<String>) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let document = Document(
            schemaVersion: Self.schemaVersion,
            projectIDs: projectIDs.sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(document).write(to: fileURL, options: [.atomic])
    }
}
