import AVFoundation
import Foundation
import ImageIO

/// Reads passive local metadata for honest resolution and date facets.
/// Workshop preview thumbnails are deliberately never used as wallpaper
/// dimensions: image/video media headers and a Scene's authored projection are
/// the only dimension sources.
final class LibraryProjectMetadataResolver: @unchecked Sendable {
    typealias WallpaperDimensionsProvider = @Sendable (WallpaperProject) async -> (width: Int, height: Int)?

    private struct CacheKey: Hashable, Sendable {
        let projectID: String
        let directoryPath: String
    }

    private struct FileFingerprint: Equatable, Sendable {
        let path: String
        let modificationDate: Date?
        let fileSize: UInt64?
        let fileNumber: UInt64?
    }

    private struct MetadataFingerprint: Equatable, Sendable {
        let projectKind: String
        let workshopID: String?
        let isBundled: Bool
        let metadataFile: FileFingerprint?
        let directoryCreationDate: Date?
        let directoryModificationDate: Date?
        let steamItemState: SteamWorkshopItemState?
    }

    private struct CacheEntry: Sendable {
        let fingerprint: MetadataFingerprint
        let metadata: LibraryProjectMetadata
    }

    private let wallpaperDimensionsProvider: WallpaperDimensionsProvider?
    private let lock = NSLock()
    private var entries: [CacheKey: CacheEntry] = [:]

    init(wallpaperDimensionsProvider: WallpaperDimensionsProvider? = nil) {
        self.wallpaperDimensionsProvider = wallpaperDimensionsProvider
    }

    func resolve(
        project: WallpaperProject,
        bundledProjectDirectory: URL?,
        steamItemState: SteamWorkshopItemState? = nil
    ) async -> LibraryProjectMetadata {
        let cacheKey = Self.cacheKey(for: project)
        let fingerprint = Self.fingerprint(
            for: project,
            bundledProjectDirectory: bundledProjectDirectory,
            steamItemState: steamItemState
        )
        if let cached = cachedMetadata(for: cacheKey, matching: fingerprint) {
            return cached
        }

        let dimensions: (width: Int, height: Int)?
        if let wallpaperDimensionsProvider {
            dimensions = await wallpaperDimensionsProvider(project)
        } else {
            dimensions = await wallpaperDimensions(for: project)
        }
        let metadata = LibraryProjectMetadata(
            source: source(for: project, bundledProjectDirectory: bundledProjectDirectory),
            pixelWidth: dimensions?.width,
            pixelHeight: dimensions?.height,
            localAddedAt: fingerprint.directoryCreationDate ?? fingerprint.directoryModificationDate,
            steamUpdatedAt: steamItemState?.updatedAt,
            steamSubscribedAt: steamItemState?.subscribedAt
        )

        // Do not cache a result that raced an on-disk update. Returning it is
        // harmless for this refresh, and the next one will resolve it again.
        guard Self.fingerprint(
            for: project,
            bundledProjectDirectory: bundledProjectDirectory,
            steamItemState: steamItemState
        ) == fingerprint else {
            removeEntry(for: cacheKey, matching: fingerprint)
            return metadata
        }
        store(CacheEntry(fingerprint: fingerprint, metadata: metadata), for: cacheKey)
        return metadata
    }

    func retainProjects(_ projects: [WallpaperProject]) {
        let retainedKeys = Set(projects.map(Self.cacheKey))
        lock.lock()
        entries = entries.filter { retainedKeys.contains($0.key) }
        lock.unlock()
    }

    private func cachedMetadata(
        for key: CacheKey,
        matching fingerprint: MetadataFingerprint
    ) -> LibraryProjectMetadata? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key], entry.fingerprint == fingerprint else {
            return nil
        }
        return entry.metadata
    }

    private func store(_ entry: CacheEntry, for key: CacheKey) {
        lock.lock()
        entries[key] = entry
        lock.unlock()
    }

    private func removeEntry(for key: CacheKey, matching fingerprint: MetadataFingerprint) {
        lock.lock()
        if entries[key]?.fingerprint == fingerprint {
            entries[key] = nil
        }
        lock.unlock()
    }

    private func source(
        for project: WallpaperProject,
        bundledProjectDirectory: URL?
    ) -> LibraryProjectSource {
        if let sourceHint = project.sourceHint {
            return sourceHint
        }
        if let bundledProjectDirectory,
           project.directoryURL.standardizedFileURL.resolvingSymlinksInPath().path
            == bundledProjectDirectory.standardizedFileURL.resolvingSymlinksInPath().path {
            return .bundled
        }
        return project.workshopID == nil ? .local : .workshop
    }

    private func wallpaperDimensions(
        for project: WallpaperProject
    ) async -> (width: Int, height: Int)? {
        switch project.kind {
        case .image:
            guard let entryURL = project.entryURL else { return nil }
            return imageDimensions(at: entryURL)
        case .video:
            guard let entryURL = project.entryURL else { return nil }
            return await videoDimensions(at: entryURL)
        case .scene:
            return sceneDimensions(for: project)
        case .web, .application, .unknown:
            return nil
        }
    }

    private func imageDimensions(at url: URL) -> (width: Int, height: Int)? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options)
                as? [CFString: Any],
              let width = integer(properties[kCGImagePropertyPixelWidth]),
              let height = integer(properties[kCGImagePropertyPixelHeight]),
              width > 0,
              height > 0 else {
            return nil
        }
        return (width, height)
    }

    private func videoDimensions(at url: URL) async -> (width: Int, height: Int)? {
        guard url.isFileURL else { return nil }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let naturalSize = try? await track.load(.naturalSize),
              let preferredTransform = try? await track.load(.preferredTransform) else {
            return nil
        }
        let transformed = naturalSize.applying(preferredTransform)
        let width = Int(abs(transformed.width).rounded())
        let height = Int(abs(transformed.height).rounded())
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }

    private func sceneDimensions(at data: Data) -> (width: Int, height: Int)? {
        guard let root = try? JSONDecoder().decode([String: JSONValue].self, from: data),
              let general = root["general"]?.objectValue,
              let projection = general["orthogonalprojection"]?.objectValue,
              let width = projection["width"]?.intValue,
              let height = projection["height"]?.intValue,
              width > 0,
              height > 0 else {
            return nil
        }
        return (width, height)
    }

    private func sceneDimensions(for project: WallpaperProject) -> (width: Int, height: Int)? {
        let looseSceneURL = project.entryURL
            ?? project.directoryURL.appendingPathComponent("scene.json", isDirectory: false)
        if let values = try? looseSceneURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]), values.isRegularFile == true, values.isSymbolicLink != true,
           let data = try? Data(contentsOf: looseSceneURL),
           let dimensions = sceneDimensions(at: data) {
            return dimensions
        }

        guard let packageURL = project.scenePackageURL else { return nil }
        guard let entryName = project.sceneEntryPath else { return nil }
        guard let data = try? ScenePackageExtractor().data(
            forEntryNamed: entryName,
            in: packageURL
        ) else {
            return nil
        }
        return sceneDimensions(at: data)
    }

    private func integer(_ value: Any?) -> Int? {
        switch value {
        case let value as NSNumber: value.intValue
        case let value as Int: value
        default: nil
        }
    }

    private static func cacheKey(for project: WallpaperProject) -> CacheKey {
        CacheKey(
            projectID: project.id,
            directoryPath: canonicalPath(project.directoryURL)
        )
    }

    private static func fingerprint(
        for project: WallpaperProject,
        bundledProjectDirectory: URL?,
        steamItemState: SteamWorkshopItemState?
    ) -> MetadataFingerprint {
        let directoryAttributes = try? FileManager.default.attributesOfItem(
            atPath: project.directoryURL.path
        )
        let bundledPath = bundledProjectDirectory.map(canonicalPath)
        let directoryPath = canonicalPath(project.directoryURL)
        return MetadataFingerprint(
            projectKind: project.kind.rawValue,
            workshopID: project.workshopID,
            isBundled: bundledPath == directoryPath,
            metadataFile: metadataFileURL(for: project).flatMap(fileFingerprint),
            directoryCreationDate: directoryAttributes?[.creationDate] as? Date,
            directoryModificationDate: directoryAttributes?[.modificationDate] as? Date,
            steamItemState: steamItemState
        )
    }

    private static func metadataFileURL(for project: WallpaperProject) -> URL? {
        switch project.kind {
        case .image, .video:
            return project.entryURL
        case .scene:
            let looseSceneURL = project.entryURL
                ?? project.directoryURL.appendingPathComponent("scene.json", isDirectory: false)
            if let values = try? looseSceneURL.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ]), values.isRegularFile == true, values.isSymbolicLink != true {
                return looseSceneURL
            }
            return project.scenePackageURL
        case .web, .application, .unknown:
            return nil
        }
    }

    private static func fileFingerprint(at url: URL) -> FileFingerprint? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return FileFingerprint(
            path: canonicalPath(url),
            modificationDate: attributes[.modificationDate] as? Date,
            fileSize: (attributes[.size] as? NSNumber)?.uint64Value,
            fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
