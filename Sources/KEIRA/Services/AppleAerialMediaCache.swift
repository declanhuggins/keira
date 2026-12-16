import Darwin
import Foundation

/// Resolves Apple's catalog-only Aerial URLs to stable local 4K movie files.
/// Desktop playback may stream directly, but the public screen saver and the
/// WallpaperAgent extension require a regular local file that survives an app
/// rebuild and can be copied into their independently owned runtime state.
actor AppleAerialMediaCache {
    typealias Downloader = @Sendable (
        _ sourceURL: URL,
        _ stagingURL: URL,
        _ maximumByteCount: Int64
    ) async throws -> Void

    static let maximumVideoByteCount: Int64 = 3 * 1_024 * 1_024 * 1_024
    static let maximumCachedVideoCount = 8
    static let maximumCacheByteCount: Int64 = 8 * 1_024 * 1_024 * 1_024

    private let cacheDirectoryURL: URL
    private let systemAerialVideoDirectoryURL: URL
    private let fileManager: FileManager
    private let downloader: Downloader

    init(
        cacheDirectoryURL: URL = KEIRAFileSystemPaths.current.appleAerialVideoCacheDirectory,
        systemAerialVideoDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/com.apple.wallpaper/aerials/videos",
                isDirectory: true
            ),
        fileManager: FileManager = .default,
        downloader: @escaping Downloader = AppleAerialMediaCache.download
    ) {
        self.cacheDirectoryURL = cacheDirectoryURL.standardizedFileURL
        self.systemAerialVideoDirectoryURL = systemAerialVideoDirectoryURL.standardizedFileURL
        self.fileManager = fileManager
        self.downloader = downloader
    }

    /// Looks up an already available movie without downloading, creating a cache
    /// directory, or changing permissions. Desktop restoration can resolve local
    /// full-quality media before deciding whether remote streaming is permitted.
    func cachedVideoURL(for sourceURL: URL, projectID: String) throws -> URL? {
        if sourceURL.isFileURL {
            try validateVideoFile(sourceURL, requiresCacheContainment: false)
            return sourceURL.standardizedFileURL
        }
        guard AppleAerialVideoSourcePolicy.allows(sourceURL),
              let assetID = Self.assetID(from: projectID) else {
            throw AppleAerialMediaCacheError.untrustedSource(sourceURL)
        }

        if try isExistingSafeDirectory(systemAerialVideoDirectoryURL) {
            for pathExtension in ["mov", "mp4", "m4v"] {
                let systemURL = systemAerialVideoDirectoryURL.appendingPathComponent(
                    "\(assetID).\(pathExtension)",
                    isDirectory: false
                )
                if (try? validateVideoFile(systemURL, requiresCacheContainment: false)) != nil {
                    return systemURL.standardizedFileURL
                }
            }
        }

        guard try isExistingSafeDirectory(cacheDirectoryURL) else { return nil }
        let destinationURL = cacheDirectoryURL.appendingPathComponent(
            "\(assetID).\(sourceURL.pathExtension.lowercased())",
            isDirectory: false
        )
        if (try? validateVideoFile(destinationURL, requiresCacheContainment: true)) != nil {
            return destinationURL
        }
        switch try Self.fileNodeKind(at: destinationURL) {
        case .missing, .regularFile:
            return nil
        case .directory, .symbolicLink, .other:
            throw AppleAerialMediaCacheError.unsafeCache(destinationURL)
        }
    }

    /// Returns an existing Apple-owned download when available, otherwise
    /// downloads the exact allowlisted 4K catalog URL into Keira's cache.
    func localVideoURL(for sourceURL: URL, projectID: String) async throws -> URL {
        if let existingURL = try cachedVideoURL(for: sourceURL, projectID: projectID) {
            return existingURL
        }
        // The lookup already validates remote source and project identity; keep
        // this guard local to the download path as well.
        guard AppleAerialVideoSourcePolicy.allows(sourceURL),
              let assetID = Self.assetID(from: projectID) else {
            throw AppleAerialMediaCacheError.untrustedSource(sourceURL)
        }
        try prepareCacheDirectory()
        let destinationURL = cacheDirectoryURL.appendingPathComponent(
            "\(assetID).\(sourceURL.pathExtension.lowercased())",
            isDirectory: false
        )

        switch try Self.fileNodeKind(at: destinationURL) {
        case .missing, .regularFile:
            break
        case .directory, .symbolicLink, .other:
            throw AppleAerialMediaCacheError.unsafeCache(destinationURL)
        }

        let stagingURL = cacheDirectoryURL.appendingPathComponent(
            ".\(assetID).\(UUID().uuidString).download",
            isDirectory: false
        )
        defer { try? fileManager.removeItem(at: stagingURL) }
        try await downloader(sourceURL, stagingURL, Self.maximumVideoByteCount)
        try validateVideoFile(stagingURL, requiresCacheContainment: true)
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: stagingURL.path
        )

        let renameResult = stagingURL.withUnsafeFileSystemRepresentation { sourcePath in
            destinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return EINVAL }
                return Darwin.rename(sourcePath, destinationPath)
            }
        }
        guard renameResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return destinationURL
    }

    /// Prunes only Keira-owned Aerial downloads after the new handoff is
    /// committed, so the prior public screen saver never points into a file
    /// removed halfway through a wallpaper switch.
    func prune(
        preserving protectedURLs: Set<URL>,
        maximumCachedVideoCount: Int = AppleAerialMediaCache.maximumCachedVideoCount,
        maximumCacheByteCount: Int64 = AppleAerialMediaCache.maximumCacheByteCount
    ) {
        guard (try? prepareCacheDirectory()) != nil,
              let contents = try? fileManager.contentsOfDirectory(
                  at: cacheDirectoryURL,
                  includingPropertiesForKeys: [
                      .isRegularFileKey,
                      .isSymbolicLinkKey,
                      .fileSizeKey,
                      .contentModificationDateKey,
                  ],
                  options: [.skipsHiddenFiles]
              ) else { return }

        struct Entry {
            let url: URL
            let size: Int64
            let modifiedAt: Date
        }
        let protectedPaths = Set(protectedURLs.map { $0.standardizedFileURL.path })
        var entries: [Entry] = contents.compactMap { url in
            guard ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [
                      .isRegularFileKey,
                      .isSymbolicLinkKey,
                      .fileSizeKey,
                      .contentModificationDateKey,
                  ]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else { return nil }
            return Entry(
                url: url.standardizedFileURL,
                size: Int64(max(values.fileSize ?? 0, 0)),
                modifiedAt: values.contentModificationDate ?? .distantPast
            )
        }
        var remainingCount = entries.count
        var totalBytes = entries.reduce(Int64(0)) { partial, entry in
            let (value, overflow) = partial.addingReportingOverflow(entry.size)
            return overflow ? .max : value
        }
        let maximumCount = max(1, maximumCachedVideoCount)
        let maximumBytes = max(Self.maximumVideoByteCount, maximumCacheByteCount)
        guard entries.count > maximumCount
                || totalBytes > maximumBytes else { return }
        entries.sort {
            $0.modifiedAt == $1.modifiedAt
                ? $0.url.lastPathComponent < $1.url.lastPathComponent
                : $0.modifiedAt < $1.modifiedAt
        }
        for entry in entries {
            guard remainingCount > maximumCount
                    || totalBytes > maximumBytes else { break }
            guard !protectedPaths.contains(entry.url.path) else { continue }
            do {
                try fileManager.removeItem(at: entry.url)
                totalBytes = max(0, totalBytes - entry.size)
                remainingCount -= 1
            } catch {
                continue
            }
        }
    }

    private func prepareCacheDirectory() throws {
        try fileManager.createDirectory(
            at: cacheDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let values = try cacheDirectoryURL.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw AppleAerialMediaCacheError.unsafeCache(cacheDirectoryURL)
        }
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: cacheDirectoryURL.path
        )
    }

    private func isExistingSafeDirectory(_ url: URL) throws -> Bool {
        switch try Self.fileNodeKind(at: url) {
        case .missing:
            return false
        case .directory:
            return true
        case .regularFile, .symbolicLink, .other:
            throw AppleAerialMediaCacheError.unsafeCache(url)
        }
    }

    private func validateVideoFile(
        _ url: URL,
        requiresCacheContainment: Bool
    ) throws {
        let canonicalURL = url.standardizedFileURL
        guard canonicalURL.isFileURL,
              ["mov", "mp4", "m4v", "download"].contains(
                  canonicalURL.pathExtension.lowercased()
              ),
              !requiresCacheContainment
                  || canonicalURL.deletingLastPathComponent() == cacheDirectoryURL,
              let values = try? canonicalURL.resourceValues(forKeys: [
                  .isRegularFileKey,
                  .isSymbolicLinkKey,
                  .fileSizeKey,
              ]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize,
              fileSize > 0,
              Int64(fileSize) <= Self.maximumVideoByteCount else {
            throw AppleAerialMediaCacheError.invalidDownload(url)
        }
    }

    private nonisolated static func assetID(from projectID: String) -> String? {
        let prefix = "macos-aerial:"
        guard projectID.hasPrefix(prefix),
              let uuid = UUID(uuidString: String(projectID.dropFirst(prefix.count))) else {
            return nil
        }
        return uuid.uuidString
    }

    private enum FileNodeKind {
        case missing
        case regularFile
        case directory
        case symbolicLink
        case other
    }

    private nonisolated static func fileNodeKind(at url: URL) throws -> FileNodeKind {
        var status = stat()
        let result: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return Darwin.lstat(path, &status)
        }
        if result != 0 {
            if errno == ENOENT { return .missing }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        switch status.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFREG): return .regularFile
        case mode_t(S_IFDIR): return .directory
        case mode_t(S_IFLNK): return .symbolicLink
        default: return .other
        }
    }

    private nonisolated static func download(
        sourceURL: URL,
        stagingURL: URL,
        maximumByteCount: Int64
    ) async throws {
        guard AppleAerialVideoSourcePolicy.allows(sourceURL) else {
            throw AppleAerialMediaCacheError.untrustedSource(sourceURL)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 30 * 60
        let delegate = AppleAerialDownloadRedirectDelegate()
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: sourceURL)
        request.httpMethod = "GET"
        request.setValue("video/quicktime,video/mp4", forHTTPHeaderField: "Accept")
        let (temporaryURL, response) = try await session.download(for: request)
        guard let response = response as? HTTPURLResponse,
              response.statusCode == 200,
              let finalURL = response.url,
              AppleAerialVideoSourcePolicy.allows(finalURL),
              response.expectedContentLength <= 0
                  || response.expectedContentLength <= maximumByteCount else {
            throw AppleAerialMediaCacheError.invalidResponse
        }
        let fileSize = try temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard fileSize > 0, Int64(fileSize) <= maximumByteCount else {
            throw AppleAerialMediaCacheError.invalidDownload(temporaryURL)
        }
        try FileManager.default.copyItem(at: temporaryURL, to: stagingURL)
    }
}

private final class AppleAerialDownloadRedirectDelegate: NSObject, URLSessionTaskDelegate,
    @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, AppleAerialVideoSourcePolicy.allows(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum AppleAerialMediaCacheError: LocalizedError {
    case untrustedSource(URL)
    case unsafeCache(URL)
    case invalidResponse
    case invalidDownload(URL)

    var errorDescription: String? {
        switch self {
        case .untrustedSource:
            "The Apple Aerial source is not on Keira's trusted macOS media endpoint."
        case .unsafeCache:
            "Keira's Apple Aerial cache is not a safe local directory."
        case .invalidResponse:
            "Apple did not return a valid full-resolution Aerial video."
        case .invalidDownload:
            "The downloaded Apple Aerial video is empty, unsafe, or too large."
        }
    }
}
