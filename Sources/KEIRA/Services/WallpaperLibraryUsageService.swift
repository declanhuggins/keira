import Foundation

struct WallpaperLibraryUsageCategory: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case steam
        case imported
        case workshop
        case custom
    }

    let id: String
    let kind: Kind
    let title: String
    let directoryURL: URL
    let byteCount: Int64
    let fileCount: Int
}

struct WallpaperLibraryUsageSnapshot: Equatable, Sendable {
    let categories: [WallpaperLibraryUsageCategory]
    let measuredAt: Date

    var totalByteCount: Int64 {
        categories.reduce(0) { partial, category in
            let (sum, overflow) = partial.addingReportingOverflow(category.byteCount)
            return overflow ? .max : sum
        }
    }

    var totalFileCount: Int {
        categories.reduce(0) { $0 + $1.fileCount }
    }
}

/// Measures wallpaper libraries without modifying them. Steam locations come
/// from the same locator used for library scans, so the primary Steam library
/// and every library listed in `libraryfolders.vdf` are included.
struct WallpaperLibraryUsageService {
    private struct LibraryDefinition {
        let kind: WallpaperLibraryUsageCategory.Kind
        let title: String
        let directoryURL: URL
    }

    private let paths: KEIRAFileSystemPaths
    private let locator: SteamLibraryLocator
    private let fileManager: FileManager

    init(
        paths: KEIRAFileSystemPaths = .current,
        locator: SteamLibraryLocator = SteamLibraryLocator(),
        fileManager: FileManager = .default
    ) {
        self.paths = paths
        self.locator = locator
        self.fileManager = fileManager
    }

    func usageSnapshot(
        customRoots: [URL],
        now: Date = Date()
    ) throws -> WallpaperLibraryUsageSnapshot {
        let definitions = libraryDefinitions(customRoots: customRoots)
        let categories = try definitions.map { definition in
            let usage = try directoryUsage(definition.directoryURL)
            return WallpaperLibraryUsageCategory(
                id: definition.directoryURL.path,
                kind: definition.kind,
                title: definition.title,
                directoryURL: definition.directoryURL,
                byteCount: usage.bytes,
                fileCount: usage.files
            )
        }
        return WallpaperLibraryUsageSnapshot(categories: categories, measuredAt: now)
    }

    private func libraryDefinitions(customRoots: [URL]) -> [LibraryDefinition] {
        var definitions: [LibraryDefinition] = []

        for directory in locator.discoverWorkshopContentDirectories(customRoots: customRoots) {
            let canonical = directory.standardizedFileURL.resolvingSymlinksInPath()
            appendIfDistinct(
                LibraryDefinition(
                    kind: .steam,
                    title: "Steam Workshop (\(steamLibraryName(for: canonical)))",
                    directoryURL: canonical
                ),
                to: &definitions
            )
        }

        for managed in [
            LibraryDefinition(
                kind: .imported,
                title: "Imported wallpapers",
                directoryURL: paths.importedWallpapersRoot
            ),
            LibraryDefinition(
                kind: .workshop,
                title: "Keira Workshop downloads",
                directoryURL: paths.workshopRoot
            ),
        ] where isDirectory(managed.directoryURL) {
            appendIfDistinct(managed, to: &definitions)
        }

        for root in customRoots {
            let canonical = root.standardizedFileURL.resolvingSymlinksInPath()
            guard isDirectory(canonical) else { continue }
            appendIfDistinct(
                LibraryDefinition(
                    kind: .custom,
                    title: "Custom (\(canonical.lastPathComponent))",
                    directoryURL: canonical
                ),
                to: &definitions
            )
        }

        return definitions
    }

    private func appendIfDistinct(
        _ candidate: LibraryDefinition,
        to definitions: inout [LibraryDefinition]
    ) {
        let candidateComponents = candidate.directoryURL.standardizedFileURL.pathComponents
        guard !definitions.contains(where: { existing in
            let existingComponents = existing.directoryURL.standardizedFileURL.pathComponents
            return candidateComponents.starts(with: existingComponents)
                || existingComponents.starts(with: candidateComponents)
        }) else { return }
        definitions.append(candidate)
    }

    private func steamLibraryName(for contentDirectory: URL) -> String {
        var libraryRoot = contentDirectory
        for _ in 0..<4 {
            libraryRoot.deleteLastPathComponent()
        }
        return libraryRoot.lastPathComponent.isEmpty ? "Steam" : libraryRoot.lastPathComponent
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    private func directoryUsage(_ directoryURL: URL) throws -> (bytes: Int64, files: Int) {
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in false }
        ) else { return (0, 0) }

        var byteCount: Int64 = 0
        var fileCount = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isRegularFile == true else { continue }
            let size = Int64(max(values.fileSize ?? 0, 0))
            let (sum, overflow) = byteCount.addingReportingOverflow(size)
            byteCount = overflow ? .max : sum
            fileCount += 1
        }
        return (byteCount, fileCount)
    }
}
