import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum WorkshopPreviewInstallPhase: String, Sendable {
    case downloading
    case verifying
    case installing
}

enum WorkshopPreviewInstallError: Error, Equatable, LocalizedError, Sendable {
    case unavailable
    case invalidResponse
    case tooLarge
    case invalidImage
    case unsafeDestination
    case filesystem(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "This Workshop item does not expose a public preview that Keira can install."
        case .invalidResponse:
            "Steam returned an invalid preview response."
        case .tooLarge:
            "The Workshop preview exceeds Keira’s 12 MiB mobile limit."
        case .invalidImage:
            "The Workshop preview is not a supported, safely decodable image."
        case .unsafeDestination:
            "Keira refused an unsafe preview-library location."
        case .filesystem(let detail):
            "Keira could not install the preview: \(detail)"
        }
    }
}

/// Installs Steam's public preview as a standalone still wallpaper. This does
/// not pretend to be the protected animated Workshop project.
actor WorkshopPreviewInstaller {
    typealias ProgressHandler = @Sendable (WorkshopPreviewInstallPhase) async -> Void

    private static let maximumBytes = 12 * 1_024 * 1_024
    private static let maximumPixels: Int64 = 64_000_000
    private static let maximumStagingEntries = 256

    private let root: URL
    private let session: URLSession
    private let fileManager: FileManager

    init(
        root: URL = AppPaths.workshopPreviewRoot,
        session: URLSession? = nil,
        fileManager: FileManager = .default
    ) {
        self.root = root.standardizedFileURL
        self.fileManager = fileManager
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpShouldSetCookies = false
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 45
            self.session = URLSession(
                configuration: configuration,
                delegate: WorkshopPreviewRedirectRejector(),
                delegateQueue: nil
            )
        }
    }

    func install(
        _ metadata: SteamWorkshopMetadata,
        progress: ProgressHandler? = nil
    ) async throws -> WallpaperProject {
        guard let previewURL = metadata.previewURL,
              Self.isAllowedPreviewURL(previewURL) else {
            throw WorkshopPreviewInstallError.unavailable
        }

        await progress?(.downloading)
        let sourceData = try await downloadImage(from: previewURL)
        try Task.checkCancellation()

        await progress?(.verifying)
        guard let imageData = Self.normalizedStill(from: sourceData) else {
            throw WorkshopPreviewInstallError.invalidImage
        }

        let libraryRoot = try prepareRoot()
        let stagingContainer = try prepareStagingRoot(under: libraryRoot)
        let staged = stagingContainer.appendingPathComponent(
            ".preview-\(metadata.id.rawValue)-\(UUID().uuidString.lowercased())",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: staged,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw WorkshopPreviewInstallError.filesystem(error.localizedDescription)
        }
        defer { try? fileManager.removeItem(at: staged) }

        do {
            let imageName = "wallpaper.jpg"
            let imageURL = staged.appendingPathComponent(imageName, isDirectory: false)
            try imageData.write(
                to: imageURL,
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: imageURL.path
            )

            let project: [String: Any] = [
                "title": metadata.title,
                "description": metadata.summary,
                "type": "image",
                "file": imageName,
                "preview": imageName,
                "workshopid": metadata.id.rawValue,
                "contentrating": metadata.contentRating.rawValue,
                "tags": metadata.tags + ["Keira Still Preview"],
                "keira_mobile_source": "steam_public_preview",
            ]
            let manifest = try JSONSerialization.data(
                withJSONObject: project,
                options: [.prettyPrinted, .sortedKeys]
            )
            let manifestURL = staged.appendingPathComponent("project.json", isDirectory: false)
            try manifest.write(
                to: manifestURL,
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: manifestURL.path
            )

            _ = try ProjectParser().parse(directoryURL: staged)
            try Task.checkCancellation()
            await progress?(.installing)
            let destination = libraryRoot.appendingPathComponent(
                metadata.id.rawValue,
                isDirectory: true
            )
            try atomicInstall(staged: staged, destination: destination)
            return try ProjectParser().parse(directoryURL: destination)
        } catch let error as WorkshopPreviewInstallError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WorkshopPreviewInstallError.filesystem(error.localizedDescription)
        }
    }

    private func downloadImage(from url: URL) async throws -> Data {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 20
        )
        request.setValue("image/*", forHTTPHeaderField: "Accept")

        let bytes: URLSession.AsyncBytes
        let rawResponse: URLResponse
        do {
            (bytes, rawResponse) = try await session.bytes(
                for: request,
                delegate: WorkshopPreviewRedirectRejector()
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WorkshopPreviewInstallError.invalidResponse
        }

        guard let response = rawResponse as? HTTPURLResponse,
              response.statusCode == 200,
              let responseURL = response.url,
              responseURL.scheme?.lowercased() == "https",
              responseURL.host?.lowercased() == url.host?.lowercased(),
              responseURL.path == url.path,
              responseURL.query == url.query else {
            bytes.task.cancel()
            throw WorkshopPreviewInstallError.invalidResponse
        }
        let contentType = response.value(forHTTPHeaderField: "Content-Type")?
            .split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let contentType, contentType.hasPrefix("image/") else {
            bytes.task.cancel()
            throw WorkshopPreviewInstallError.invalidResponse
        }
        if response.expectedContentLength > Int64(Self.maximumBytes) {
            bytes.task.cancel()
            throw WorkshopPreviewInstallError.tooLarge
        }

        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        do {
            for try await byte in bytes {
                guard data.count < Self.maximumBytes else {
                    bytes.task.cancel()
                    throw WorkshopPreviewInstallError.tooLarge
                }
                data.append(byte)
            }
        } catch let error as WorkshopPreviewInstallError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WorkshopPreviewInstallError.invalidResponse
        }
        guard !data.isEmpty else { throw WorkshopPreviewInstallError.invalidResponse }
        return data
    }

    private func prepareRoot() throws -> URL {
        do {
            try fileManager.createDirectory(
                at: root,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let values = try root.resourceValues(forKeys: [
                .isDirectoryKey, .isSymbolicLinkKey,
            ])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw WorkshopPreviewInstallError.unsafeDestination
            }
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            var excludedRoot = root
            var backupValues = URLResourceValues()
            backupValues.isExcludedFromBackup = true
            try excludedRoot.setResourceValues(backupValues)
            return root
        } catch let error as WorkshopPreviewInstallError {
            throw error
        } catch {
            throw WorkshopPreviewInstallError.filesystem(error.localizedDescription)
        }
    }

    private func prepareStagingRoot(under root: URL) throws -> URL {
        let staging = root.appendingPathComponent(".staging", isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: staging,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            guard fileManager.fileExists(atPath: staging.path) else {
                throw WorkshopPreviewInstallError.filesystem(error.localizedDescription)
            }
        }
        do {
            let values = try staging.resourceValues(forKeys: [
                .isDirectoryKey, .isSymbolicLinkKey,
            ])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw WorkshopPreviewInstallError.unsafeDestination
            }
            let children = try fileManager.contentsOfDirectory(
                at: staging,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            )
            guard children.count <= Self.maximumStagingEntries else {
                throw WorkshopPreviewInstallError.unsafeDestination
            }
            for child in children where Self.isOwnedStagingName(child.lastPathComponent) {
                try fileManager.removeItem(at: child)
            }
            return staging
        } catch let error as WorkshopPreviewInstallError {
            throw error
        } catch {
            throw WorkshopPreviewInstallError.filesystem(error.localizedDescription)
        }
    }

    private func atomicInstall(staged: URL, destination: URL) throws {
        guard staged.deletingLastPathComponent().lastPathComponent == ".staging",
              destination.deletingLastPathComponent().standardizedFileURL == root else {
            throw WorkshopPreviewInstallError.unsafeDestination
        }
        do {
            if fileManager.fileExists(atPath: destination.path) {
                let values = try destination.resourceValues(forKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey,
                ])
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    throw WorkshopPreviewInstallError.unsafeDestination
                }
                let result = staged.path.withCString { stagedPath in
                    destination.path.withCString { destinationPath in
                        renamex_np(stagedPath, destinationPath, UInt32(RENAME_SWAP))
                    }
                }
                guard result == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                try fileManager.moveItem(at: staged, to: destination)
            }
        } catch let error as WorkshopPreviewInstallError {
            throw error
        } catch {
            throw WorkshopPreviewInstallError.filesystem(error.localizedDescription)
        }
    }

    private nonisolated static func isAllowedPreviewURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.fragment == nil,
              let host = url.host?.lowercased() else { return false }
        let domains = [
            "steamusercontent.com",
            "steamuserimages-a.akamaihd.net",
            "steamstatic.com",
        ]
        return domains.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    private nonisolated static func normalizedStill(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ), CGImageSourceGetCount(source) > 0,
        let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? [CFString: Any],
        let width = (sourceProperties[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
        let height = (sourceProperties[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
        width > 0, height > 0,
        width <= 16_384, height <= 16_384 else { return nil }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= maximumPixels else { return nil }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4_096,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
        guard let firstFrame = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            thumbnailOptions
        ) else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let destinationProperties = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
        ] as CFDictionary
        CGImageDestinationAddImage(destination, firstFrame, destinationProperties)
        guard CGImageDestinationFinalize(destination),
              output.length > 0, output.length <= maximumBytes else { return nil }
        return output as Data
    }

    private nonisolated static func isOwnedStagingName(_ name: String) -> Bool {
        guard name.hasPrefix(".preview-") else { return false }
        let suffix = String(name.suffix(36))
        return UUID(uuidString: suffix) != nil
    }
}

private final class WorkshopPreviewRedirectRejector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
