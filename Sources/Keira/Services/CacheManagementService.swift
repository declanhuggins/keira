import Foundation

struct CacheUsageCategory: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let directoryURL: URL
    let byteCount: Int64
    let fileCount: Int
}

struct CacheUsageSnapshot: Equatable, Sendable {
    let categories: [CacheUsageCategory]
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

enum CacheManagementError: Error, LocalizedError, Sendable {
    case unsafeCacheRoot(URL)
    case unsafeCacheEntry(URL)

    var errorDescription: String? {
        switch self {
        case .unsafeCacheRoot:
            "Keira's cache directory is not a safe local directory."
        case .unsafeCacheEntry(let url):
            "Keira did not modify an unexpected cache item at \(url.path)."
        }
    }
}

/// Inspects and clears only Keira-owned cache directories. Symbolic links are
/// never followed, and protected files (for example the active screen-saver
/// handoff source) remain in place.
struct CacheManagementService {
    private struct CategoryDefinition: Sendable {
        let id: String
        let title: String
        let directoryURL: URL
    }

    private let cacheRoot: URL
    private let screenSaverHandoffURL: URL
    private let fileManager: FileManager
    private let categories: [CategoryDefinition]

    init(
        paths: KeiraFileSystemPaths = .current,
        fileManager: FileManager = .default
    ) {
        cacheRoot = paths.cachesRoot.standardizedFileURL
        screenSaverHandoffURL = paths.screenSaverHandoffURL.standardizedFileURL
        self.fileManager = fileManager
        categories = [
            CategoryDefinition(
                id: "apple-aerials",
                title: "Apple Aerial videos",
                directoryURL: paths.appleAerialVideoCacheDirectory.standardizedFileURL
            ),
            CategoryDefinition(
                id: "desktop-pictures",
                title: "macOS Pictures",
                directoryURL: paths.appleDesktopPictureCacheDirectory.standardizedFileURL
            ),
            CategoryDefinition(
                id: "system-wallpaper",
                title: "Wallpaper snapshots",
                directoryURL: paths.systemWallpaperSnapshotsDirectory.standardizedFileURL
            ),
            CategoryDefinition(
                id: "scene-runtime",
                title: "Scene runtime",
                directoryURL: paths.sceneStatusDirectory.standardizedFileURL
            ),
        ]
    }

    func usageSnapshot(now: Date = Date()) throws -> CacheUsageSnapshot {
        try validateCacheRoot(ifPresent: true)
        let measured = try categories.map { definition in
            let usage = try directoryUsage(definition.directoryURL)
            return CacheUsageCategory(
                id: definition.id,
                title: definition.title,
                directoryURL: definition.directoryURL,
                byteCount: usage.bytes,
                fileCount: usage.files
            )
        }
        return CacheUsageSnapshot(categories: measured, measuredAt: now)
    }

    @discardableResult
    func clear(
        categoryID: String? = nil,
        preserving protectedURLs: Set<URL> = []
    ) throws -> CacheUsageSnapshot {
        try validateCacheRoot(ifPresent: true)
        let protectedPaths = Set(
            protectedURLs.union(protectedHandoffURLs()).map { $0.standardizedFileURL.path }
        )
        let selected = categories.filter { categoryID == nil || $0.id == categoryID }
        for category in selected {
            try clearDirectory(category.directoryURL, protectedPaths: protectedPaths)
        }
        return try usageSnapshot()
    }

    private func validateCacheRoot(ifPresent: Bool) throws {
        guard fileManager.fileExists(atPath: cacheRoot.path) else {
            if ifPresent { return }
            throw CacheManagementError.unsafeCacheRoot(cacheRoot)
        }
        let values = try cacheRoot.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CacheManagementError.unsafeCacheRoot(cacheRoot)
        }
    }

    private func directoryUsage(_ directoryURL: URL) throws -> (bytes: Int64, files: Int) {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return (0, 0) }
        try validateManagedDirectory(directoryURL)
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
            ],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in false }
        ) else { return (0, 0) }

        var byteCount: Int64 = 0
        var fileCount = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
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

    private func clearDirectory(_ directoryURL: URL, protectedPaths: Set<String>) throws {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return }
        try validateManagedDirectory(directoryURL)
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
            ],
            options: [],
            errorHandler: { _, _ in false }
        ) else { return }

        var directories: [URL] = []
        for case let url as URL in enumerator {
            let canonical = url.standardizedFileURL
            guard canonical.pathComponents.starts(with: directoryURL.pathComponents) else {
                throw CacheManagementError.unsafeCacheEntry(url)
            }
            let values = try url.resourceValues(forKeys: [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
            ])
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values.isDirectory == true {
                directories.append(url)
                continue
            }
            guard values.isRegularFile == true else {
                throw CacheManagementError.unsafeCacheEntry(url)
            }
            guard !protectedPaths.contains(canonical.path) else { continue }
            try fileManager.removeItem(at: url)
        }

        for directory in directories.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            guard (try? fileManager.contentsOfDirectory(atPath: directory.path).isEmpty) == true else {
                continue
            }
            try fileManager.removeItem(at: directory)
        }
    }

    private func validateManagedDirectory(_ directoryURL: URL) throws {
        let canonicalRoot = cacheRoot.standardizedFileURL
        let canonicalDirectory = directoryURL.standardizedFileURL
        guard canonicalDirectory.pathComponents.starts(with: canonicalRoot.pathComponents),
              canonicalDirectory != canonicalRoot else {
            throw CacheManagementError.unsafeCacheRoot(directoryURL)
        }
        let values = try canonicalDirectory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CacheManagementError.unsafeCacheRoot(directoryURL)
        }
    }

    private func protectedHandoffURLs() -> Set<URL> {
        struct Handoff: Decodable {
            let sourcePath: String
            let fallbackSourcePath: String?
        }
        guard let data = try? Data(contentsOf: screenSaverHandoffURL),
              let handoff = try? JSONDecoder().decode(Handoff.self, from: data) else {
            return []
        }
        return Set([handoff.sourcePath, handoff.fallbackSourcePath].compactMap { path in
            guard let path, path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path).standardizedFileURL
        })
    }
}
