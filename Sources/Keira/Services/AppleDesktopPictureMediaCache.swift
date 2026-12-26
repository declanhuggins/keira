import CryptoKit
import Darwin
import Foundation
import ImageIO

/// Materializes catalog-only macOS pictures on first use. Apple ships their
/// small thumbnails with the OS and publishes the full HEIC/JPEG in a bounded
/// MobileAsset ZIP; the desktop renderer receives only a validated local image.
actor AppleDesktopPictureMediaCache {
    typealias Downloader = @Sendable (URL, URL, Int64) async throws -> Void
    typealias Extractor = @Sendable (URL, URL) async throws -> Void

    static let maximumArchiveByteCount: Int64 = 768 * 1_024 * 1_024
    static let maximumExtractedByteCount: Int64 = 1_024 * 1_024 * 1_024
    static let maximumExtractedNodeCount = 256

    private static let imageExtensions: Set<String> = [
        "heic", "heif", "jpg", "jpeg", "png", "tif", "tiff",
    ]

    private let cacheDirectoryURL: URL
    private let fileManager: FileManager
    private let downloader: Downloader
    private let extractor: Extractor

    init(
        cacheDirectoryURL: URL = KeiraFileSystemPaths.current.appleDesktopPictureCacheDirectory,
        fileManager: FileManager = .default,
        downloader: @escaping Downloader = AppleDesktopPictureMediaCache.download,
        extractor: @escaping Extractor = AppleDesktopPictureMediaCache.extract
    ) {
        self.cacheDirectoryURL = cacheDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        self.fileManager = fileManager
        self.downloader = downloader
        self.extractor = extractor
    }

    func localImageURL(for sourceURL: URL, projectID: String) async throws -> URL {
        if sourceURL.isFileURL {
            try validateImage(sourceURL, requiresCacheContainment: false)
            return Self.canonicalExistingURL(sourceURL)
        }
        guard projectID.hasPrefix("macos-picture:"),
              AppleDesktopPictureSourcePolicy.allows(sourceURL) else {
            throw AppleDesktopPictureMediaCacheError.untrustedSource(sourceURL)
        }

        try prepareCacheDirectory()
        let cacheKey = Self.cacheKey(for: sourceURL)
        if let cached = cachedImageURL(cacheKey: cacheKey) {
            return cached
        }

        let workURL = cacheDirectoryURL.appendingPathComponent(
            ".\(cacheKey)-\(UUID().uuidString)",
            isDirectory: true
        )
        let archiveURL = workURL.appendingPathComponent("asset.zip", isDirectory: false)
        let extractionURL = workURL.appendingPathComponent("extracted", isDirectory: true)
        defer { try? fileManager.removeItem(at: workURL) }
        try fileManager.createDirectory(
            at: extractionURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        try await downloader(sourceURL, archiveURL, Self.maximumArchiveByteCount)
        try validateArchive(archiveURL)
        try await extractor(archiveURL, extractionURL)
        let sourceImageURL = try validatedExtractedImage(in: extractionURL)
        let destinationURL = cacheDirectoryURL.appendingPathComponent(
            "\(cacheKey).\(sourceImageURL.pathExtension.lowercased())",
            isDirectory: false
        )
        let stagingURL = cacheDirectoryURL.appendingPathComponent(
            ".\(cacheKey)-\(UUID().uuidString).image",
            isDirectory: false
        )
        defer { try? fileManager.removeItem(at: stagingURL) }
        try fileManager.copyItem(at: sourceImageURL, to: stagingURL)
        try validateImage(stagingURL, requiresCacheContainment: true, permitsStagingExtension: true)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagingURL.path)

        let renameResult = stagingURL.withUnsafeFileSystemRepresentation { sourcePath in
            destinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return EINVAL }
                return Darwin.rename(sourcePath, destinationPath)
            }
        }
        guard renameResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try validateImage(destinationURL, requiresCacheContainment: true)
        return Self.canonicalExistingURL(destinationURL)
    }

    private func prepareCacheDirectory() throws {
        try fileManager.createDirectory(
            at: cacheDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let values = try cacheDirectoryURL.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw AppleDesktopPictureMediaCacheError.unsafeCache(cacheDirectoryURL)
        }
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cacheDirectoryURL.path)
    }

    private func cachedImageURL(cacheKey: String) -> URL? {
        let candidates = (try? fileManager.contentsOfDirectory(
            at: cacheDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ))?.filter {
            $0.deletingPathExtension().lastPathComponent == cacheKey
                && Self.imageExtensions.contains($0.pathExtension.lowercased())
        } ?? []
        return candidates.first { candidate in
            (try? validateImage(candidate, requiresCacheContainment: true)) != nil
        }.map(Self.canonicalExistingURL)
    }

    private func validateArchive(_ url: URL) throws {
        let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalCache = cacheDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        guard canonicalURL.deletingLastPathComponent().deletingLastPathComponent() == canonicalCache,
              let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
              ]), values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0,
              Int64(size) <= Self.maximumArchiveByteCount else {
            throw AppleDesktopPictureMediaCacheError.invalidArchive(url)
        }
    }

    private func validatedExtractedImage(in root: URL) throws -> URL {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in false }
        ) else { throw AppleDesktopPictureMediaCacheError.invalidArchive(root) }
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        var nodeCount = 0
        var totalBytes: Int64 = 0
        var images: [(url: URL, size: Int64)] = []
        for case let candidate as URL in enumerator {
            nodeCount += 1
            guard nodeCount <= Self.maximumExtractedNodeCount,
                  let values = try? candidate.resourceValues(forKeys: [
                    .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                  ]), values.isSymbolicLink != true else {
                throw AppleDesktopPictureMediaCacheError.invalidArchive(candidate)
            }
            let canonical = candidate.standardizedFileURL.resolvingSymlinksInPath()
            guard canonical.pathComponents.starts(with: canonicalRoot.pathComponents) else {
                throw AppleDesktopPictureMediaCacheError.invalidArchive(candidate)
            }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else {
                throw AppleDesktopPictureMediaCacheError.invalidArchive(candidate)
            }
            let size = Int64(max(values.fileSize ?? 0, 0))
            let (updatedBytes, overflow) = totalBytes.addingReportingOverflow(size)
            guard !overflow, updatedBytes <= Self.maximumExtractedByteCount else {
                throw AppleDesktopPictureMediaCacheError.invalidArchive(candidate)
            }
            totalBytes = updatedBytes
            if Self.imageExtensions.contains(candidate.pathExtension.lowercased()),
               Self.isDecodableImage(candidate) {
                images.append((candidate, size))
            }
        }
        guard let image = images.max(by: { $0.size < $1.size }) else {
            throw AppleDesktopPictureMediaCacheError.missingImage
        }
        return image.url
    }

    private func validateImage(
        _ url: URL,
        requiresCacheContainment: Bool,
        permitsStagingExtension: Bool = false
    ) throws {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalCache = cacheDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let supportedExtension = Self.imageExtensions.contains(canonical.pathExtension.lowercased())
            || (permitsStagingExtension && canonical.pathExtension == "image")
        guard canonical.isFileURL, supportedExtension,
              !requiresCacheContainment || canonical.deletingLastPathComponent() == canonicalCache,
              let values = try? canonical.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
              ]), values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0,
              Int64(size) <= Self.maximumExtractedByteCount,
              Self.isDecodableImage(canonical) else {
            throw AppleDesktopPictureMediaCacheError.invalidImage(url)
        }
    }

    private nonisolated static func cacheKey(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func canonicalExistingURL(_ url: URL) -> URL {
        guard let resolvedPath = url.path.withCString({ path -> String? in
            guard let result = realpath(path, nil) else { return nil }
            defer { free(result) }
            return String(cString: result)
        }) else { return url.standardizedFileURL }
        return URL(fileURLWithPath: resolvedPath, isDirectory: false)
    }

    private nonisolated static func isDecodableImage(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private nonisolated static func download(
        _ sourceURL: URL,
        _ stagingURL: URL,
        _ maximumByteCount: Int64
    ) async throws {
        guard AppleDesktopPictureSourcePolicy.allows(sourceURL) else {
            throw AppleDesktopPictureMediaCacheError.untrustedSource(sourceURL)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 30 * 60
        let delegate = AppleDesktopPictureRedirectDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temporaryURL, response) = try await session.download(from: sourceURL)
        guard let response = response as? HTTPURLResponse,
              response.statusCode == 200,
              let finalURL = response.url,
              AppleDesktopPictureSourcePolicy.allows(finalURL),
              response.expectedContentLength <= 0 || response.expectedContentLength <= maximumByteCount,
              let size = try? temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, Int64(size) <= maximumByteCount else {
            throw AppleDesktopPictureMediaCacheError.invalidResponse
        }
        try FileManager.default.copyItem(at: temporaryURL, to: stagingURL)
    }

    private nonisolated static func extract(_ archiveURL: URL, _ destinationURL: URL) async throws {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", archiveURL.path, destinationURL.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                throw AppleDesktopPictureMediaCacheError.extractionFailed
            }
        }.value
    }
}

private final class AppleDesktopPictureRedirectDelegate: NSObject, URLSessionTaskDelegate,
    @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url.map(AppleDesktopPictureSourcePolicy.allows) == true ? request : nil)
    }
}

enum AppleDesktopPictureMediaCacheError: LocalizedError {
    case untrustedSource(URL)
    case unsafeCache(URL)
    case invalidResponse
    case invalidArchive(URL)
    case extractionFailed
    case missingImage
    case invalidImage(URL)

    var errorDescription: String? {
        switch self {
        case .untrustedSource:
            "The macOS Picture source is not on Apple's trusted MobileAsset endpoint."
        case .unsafeCache:
            "Keira's macOS Picture cache is not a safe local directory."
        case .invalidResponse:
            "Apple did not return a valid full-resolution Picture package."
        case .invalidArchive:
            "The macOS Picture package is empty, unsafe, or too large."
        case .extractionFailed:
            "The macOS Picture package could not be extracted."
        case .missingImage:
            "The macOS Picture package did not contain a supported image."
        case .invalidImage:
            "The extracted macOS Picture is not a valid image."
        }
    }
}
