import AppKit
import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Produces a safe, static representation of a project and can publish it as
/// the real macOS desktop image. Keira's live windows remain the animated
/// layer; synchronizing the system image prevents the old wallpaper from
/// flashing through the menu bar, Spaces transitions, and Lock Screen.
actor SystemWallpaperSynchronizer {
    typealias DesktopImageApplier = @MainActor @Sendable (
        _ imageURL: URL,
        _ scaling: WallpaperScaling
    ) throws -> Void
    typealias VideoFrameExtractor = @Sendable (_ sourceURL: URL, _ outputURL: URL) async throws -> Void

    private static let videoExtensions: Set<String> = ["m4v", "mov", "mp4", "webm"]
    private static let maximumComposedPixelDimension = 16_384
    private static let maximumComposedPixelCount: Int64 = 67_108_864
    private static let maximumCacheFileCount = 96
    private static let maximumCacheByteCount: Int64 = 512 * 1_024 * 1_024
    private static let staleRendererHandoffAge: TimeInterval = 60 * 60

    private let cacheDirectoryURL: URL
    private let fileManager: FileManager
    private let desktopImageApplier: DesktopImageApplier
    private let videoFrameExtractor: VideoFrameExtractor
    private let videoFrameExtractionTimeout: Duration

    init(
        cacheDirectoryURL: URL = KEIRAFileSystemPaths.current.systemWallpaperSnapshotsDirectory,
        fileManager: FileManager = .default,
        desktopImageApplier: @escaping DesktopImageApplier = SystemWallpaperSynchronizer.applyDesktopImage,
        videoFrameExtractor: @escaping VideoFrameExtractor = SystemWallpaperSynchronizer.extractVideoFrame,
        videoFrameExtractionTimeout: Duration = .seconds(8)
    ) {
        self.cacheDirectoryURL = cacheDirectoryURL.standardizedFileURL
        self.fileManager = fileManager
        self.desktopImageApplier = desktopImageApplier
        self.videoFrameExtractor = videoFrameExtractor
        self.videoFrameExtractionTimeout = videoFrameExtractionTimeout
    }

    /// Updates every currently attached display and returns the exact static
    /// image URL given to `NSWorkspace`.
    @discardableResult
    func sync(project: WallpaperProject, scaling: WallpaperScaling) async throws -> URL {
        let imageURL = try await representativeImageURL(for: project)
        try await sync(imageURL: imageURL, scaling: scaling)
        return imageURL
    }

    /// Publishes a renderer-captured frame instead of falling back to a Workshop
    /// preview. Scene and Web previews are often small, square, or authored for
    /// library cards rather than the final display composition.
    func sync(imageURL: URL, scaling: WallpaperScaling) async throws {
        try validateRegularFile(imageURL)
        guard Self.isDecodableImage(imageURL) else {
            throw SystemWallpaperSynchronizationError.unreadableImage(imageURL)
        }
        try Task.checkCancellation()
        try await desktopImageApplier(imageURL.standardizedFileURL, scaling)
    }

    /// Resolves the durable last-known-good slot without trusting its extension
    /// or filename alone. This is intentionally separate from preparing the
    /// backup so provider-health recovery can activate already-committed pixels
    /// without needing the original project or renderer to still be available.
    func preparedBackupImageURL() -> URL? {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: cacheDirectoryURL,
            includingPropertiesForKeys: [
                .contentModificationDateKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        return contents
            .filter { $0.lastPathComponent.lowercased().hasPrefix("backup-current.") }
            .filter { candidate in
                let values = try? candidate.resourceValues(forKeys: [
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ])
                return values?.isRegularFile == true
                    && values?.isSymbolicLink != true
                    && (try? validateRegularFile(candidate)) != nil
                    && Self.isDecodableImage(candidate)
            }
            .sorted { lhs, rhs in
                let left = try? lhs.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate
                let right = try? rhs.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate
                return (left ?? .distantPast) > (right ?? .distantPast)
            }
            .first?
            .standardizedFileURL
    }

    /// Applies a saved still to an eligible static Desktop. A delayed native
    /// provider must retain its selection even if the backup is available.
    @discardableResult
    func restorePreparedBackup(scaling: WallpaperScaling) async throws -> URL {
        guard let backupURL = preparedBackupImageURL() else {
            throw SystemWallpaperSynchronizationError.missingSource(
                "last-known-good wallpaper backup"
            )
        }
        try await sync(imageURL: backupURL, scaling: scaling)
        return backupURL
    }

    /// Commits the current wallpaper's full-quality still to a stable,
    /// Keira-owned slot without selecting Apple's static image provider.
    /// Native animated providers can read or publish this image as their
    /// transition/crash fallback while retaining ownership of the desktop.
    func prepareBackupImage(from sourceURL: URL) async throws -> URL {
        try validateRegularFile(sourceURL)
        guard Self.isDecodableImage(sourceURL) else {
            throw SystemWallpaperSynchronizationError.unreadableImage(sourceURL)
        }
        try prepareCacheDirectory()

        let rawExtension = sourceURL.pathExtension.lowercased()
        let safeExtension = !rawExtension.isEmpty
            && rawExtension.utf8.count <= 16
            && rawExtension.utf8.allSatisfy { byte in
                (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 122)
            }
                ? rawExtension
                : "img"
        let destinationURL = cacheDirectoryURL.appendingPathComponent(
            "backup-current.\(safeExtension)",
            isDirectory: false
        )
        if sourceURL.standardizedFileURL == destinationURL.standardizedFileURL {
            await pruneCache(preserving: [destinationURL])
            return destinationURL
        }
        if (try? validateRegularFile(destinationURL)) != nil,
           Self.isDecodableImage(destinationURL),
           fileManager.contentsEqual(
               atPath: sourceURL.standardizedFileURL.path,
               andPath: destinationURL.standardizedFileURL.path
           ) {
            // Startup restoration of an unchanged wallpaper must not rewrite
            // the last-known-good backup or churn its filesystem identity.
            await pruneCache(preserving: [destinationURL])
            return destinationURL
        }

        let stagingURL = cacheDirectoryURL.appendingPathComponent(
            ".backup-\(UUID().uuidString).stage",
            isDirectory: false
        )
        defer { try? fileManager.removeItem(at: stagingURL) }
        try fileManager.copyItem(at: sourceURL.standardizedFileURL, to: stagingURL)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagingURL.path)
        try validateRegularFile(stagingURL)
        guard Self.isDecodableImage(stagingURL) else {
            throw SystemWallpaperSynchronizationError.unreadableImage(stagingURL)
        }
        let handle = try FileHandle(forWritingTo: stagingURL)
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        let renameResult = stagingURL.withUnsafeFileSystemRepresentation { sourcePath in
            destinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return EINVAL }
                return Darwin.rename(sourcePath, destinationPath)
            }
        }
        guard renameResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        // A successful commit makes older differently-extended current slots
        // obsolete. Never remove them until the replacement is fully durable.
        if let contents = try? fileManager.contentsOfDirectory(
            at: cacheDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ) {
            for candidate in contents where candidate.lastPathComponent.hasPrefix("backup-current.")
                && candidate.standardizedFileURL != destinationURL.standardizedFileURL {
                let values = try? candidate.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey,
                ])
                if values?.isRegularFile == true, values?.isSymbolicLink != true {
                    try? fileManager.removeItem(at: candidate)
                }
            }
        }
        await pruneCache(preserving: [destinationURL])
        return destinationURL
    }

    /// Returns the closest static representation that public macOS APIs can
    /// consume. Image projects use their original file; video projects use a
    /// cached frame; Web and Scene projects use their authored preview or a
    /// restrained Keira-generated fallback.
    func representativeImageURL(for project: WallpaperProject) async throws -> URL {
        switch project.kind {
        case .image:
            guard let entryURL = project.entryURL else {
                throw SystemWallpaperSynchronizationError.missingSource(project.title)
            }
            try validateRegularFile(entryURL)
            guard Self.isDecodableImage(entryURL) else {
                throw SystemWallpaperSynchronizationError.unreadableImage(entryURL)
            }
            return entryURL.standardizedFileURL

        case .video:
            guard let entryURL = project.entryURL else {
                throw SystemWallpaperSynchronizationError.missingSource(project.title)
            }
            try validateRegularFile(entryURL)
            do {
                return try await videoSnapshotURL(for: entryURL, projectID: project.id)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Wallpaper Engine can catalog formats such as WMV/WebM that
                // AVFoundation cannot decode on macOS. Prefer the authored,
                // full-quality still preview over failing the public desktop
                // and screen-saver fallback with a black video surface.
                if let previewURL = project.previewURL,
                   (try? validateRegularFile(previewURL)) != nil,
                   Self.isDecodableImage(previewURL) {
                    return previewURL.standardizedFileURL
                }
                throw error
            }

        case .scene, .web:
            let renderedURL = Self.renderedSnapshotURL(
                projectID: project.id,
                cacheDirectoryURL: cacheDirectoryURL
            )
            if (try? validateRegularFile(renderedURL)) != nil,
               Self.isDecodableImage(renderedURL) {
                return renderedURL
            }
            if let previewURL = project.previewURL,
               (try? validateRegularFile(previewURL)) != nil {
                if Self.isDecodableImage(previewURL) {
                    return previewURL.standardizedFileURL
                }
                if Self.videoExtensions.contains(previewURL.pathExtension.lowercased()),
                   let snapshotURL = try? await videoSnapshotURL(
                       for: previewURL,
                       projectID: project.id
                   ) {
                    return snapshotURL
                }
            }
            return try await generatedFallbackURL(for: project)

        case .application, .unknown:
            throw SystemWallpaperSynchronizationError.unsupportedKind(project.kind)
        }
    }

    /// Persists a bounded renderer snapshot into Keira's stable fallback slot.
    /// The data is decoded before replacing the last-known-good image, so a
    /// failed WebKit snapshot cannot destroy the previous boot fallback.
    func storeRenderedSnapshot(_ data: Data, projectID: String) async throws -> URL {
        guard !data.isEmpty, data.count <= 128 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0,
              width.intValue <= 16_384, height.intValue <= 16_384,
              Int64(width.intValue) * Int64(height.intValue) <= 67_108_864,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) != nil else {
            throw SystemWallpaperSynchronizationError.unreadableSnapshot
        }

        try prepareCacheDirectory()
        let outputURL = Self.renderedSnapshotURL(
            projectID: projectID,
            cacheDirectoryURL: cacheDirectoryURL
        )
        try data.write(to: outputURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outputURL.path)
        await pruneCache(preserving: [outputURL])
        return outputURL
    }

    /// The stable renderer-owned snapshot slot for a project. The separate
    /// renderer writes a unique, untrusted handoff file; after validation Keira
    /// commits those bytes here so a failed replacement cannot destroy the
    /// project's last-known-good frame.
    nonisolated static func renderedSnapshotURL(
        projectID: String,
        cacheDirectoryURL: URL
    ) -> URL {
        cacheDirectoryURL.standardizedFileURL.appendingPathComponent(
            "rendered-\(hash(projectID)).png",
            isDirectory: false
        )
    }

    func pictureSnapshotURL(for sourceURL: URL, projectID: String, index: Int) async throws -> URL {
        try validateRegularFile(sourceURL)
        try prepareCacheDirectory()
        let key = Self.cacheKey(projectID: projectID, sourceURL: sourceURL)
        let output = cacheDirectoryURL.appendingPathComponent("picture-\(key)-\(index).jpg")
        if (try? validateRegularFile(output)) == nil || !Self.isDecodableImage(output) {
            try Task.checkCancellation()
            guard let image = AppleDynamicPicture.frame(at: index, in: sourceURL) else {
                throw SystemWallpaperSynchronizationError.frameExtractionFailed(sourceURL)
            }
            try Task.checkCancellation()
            try Self.writeJPEG(image, to: output)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        }
        await pruneCache(preserving: [output])
        return output
    }

    private func videoSnapshotURL(for sourceURL: URL, projectID: String) async throws -> URL {
        try prepareCacheDirectory()
        let outputURL = cacheDirectoryURL.appendingPathComponent(
            "video-\(Self.cacheKey(projectID: projectID, sourceURL: sourceURL)).jpg",
            isDirectory: false
        )
        if (try? validateRegularFile(outputURL)) != nil, Self.isDecodableImage(outputURL) {
            await pruneCache(preserving: [outputURL])
            return outputURL
        }
        try? fileManager.removeItem(at: outputURL)

        let temporaryURL = cacheDirectoryURL.appendingPathComponent(
            ".video-frame-\(UUID().uuidString).jpg",
            isDirectory: false
        )
        do {
            let extractor = videoFrameExtractor
            let completed = try await NativeWallpaperExtensionPublisher.firstResult(
                before: videoFrameExtractionTimeout
            ) {
                do {
                    try await extractor(sourceURL, temporaryURL)
                    return true
                } catch {
                    return false
                }
            }
            guard completed == true else {
                throw SystemWallpaperSynchronizationError.frameExtractionFailed(sourceURL)
            }
            try validateRegularFile(temporaryURL)
            guard Self.isDecodableImage(temporaryURL) else {
                throw SystemWallpaperSynchronizationError.frameExtractionFailed(sourceURL)
            }
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporaryURL.path)
            if fileManager.fileExists(atPath: outputURL.path) {
                try fileManager.removeItem(at: outputURL)
            }
            try fileManager.moveItem(at: temporaryURL, to: outputURL)
            await pruneCache(preserving: [outputURL])
            return outputURL
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            if let synchronizationError = error as? SystemWallpaperSynchronizationError {
                throw synchronizationError
            }
            throw SystemWallpaperSynchronizationError.frameExtractionFailed(sourceURL)
        }
    }

    private func generatedFallbackURL(for project: WallpaperProject) async throws -> URL {
        try prepareCacheDirectory()
        let outputURL = cacheDirectoryURL.appendingPathComponent(
            "fallback-\(Self.cacheKey(projectID: project.id, sourceURL: project.directoryURL)).jpg",
            isDirectory: false
        )
        if (try? validateRegularFile(outputURL)) != nil, Self.isDecodableImage(outputURL) {
            await pruneCache(preserving: [outputURL])
            return outputURL
        }
        try? fileManager.removeItem(at: outputURL)

        guard let context = CGContext(
            data: nil,
            width: 1_920,
            height: 1_080,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SystemWallpaperSynchronizationError.couldNotCreateFallback
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors = [
            CGColor(colorSpace: colorSpace, components: [0.035, 0.04, 0.07, 1])!,
            CGColor(colorSpace: colorSpace, components: [0.13, 0.06, 0.24, 1])!,
        ] as CFArray
        let locations: [CGFloat] = [0, 1]
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else {
            throw SystemWallpaperSynchronizationError.couldNotCreateFallback
        }
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 1_080),
            end: CGPoint(x: 1_920, y: 0),
            options: []
        )
        context.setFillColor(CGColor(colorSpace: colorSpace, components: [0.45, 0.24, 0.86, 0.14])!)
        context.fillEllipse(in: CGRect(x: 1_150, y: 250, width: 900, height: 900))

        guard let image = context.makeImage() else {
            throw SystemWallpaperSynchronizationError.couldNotCreateFallback
        }
        try Self.writeJPEG(image, to: outputURL)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outputURL.path)
        await pruneCache(preserving: [outputURL])
        return outputURL
    }

    private func validateRegularFile(_ url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/") else {
            throw SystemWallpaperSynchronizationError.invalidSourceURL(url)
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw SystemWallpaperSynchronizationError.invalidSourceURL(url)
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
            throw SystemWallpaperSynchronizationError.invalidSourceURL(cacheDirectoryURL)
        }
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cacheDirectoryURL.path)
    }

    private func pruneCache(preserving urls: [URL]) async {
        let currentDesktopURLs = await Self.currentDesktopImageURLs()
        try? Self.pruneCacheDirectory(
            cacheDirectoryURL,
            preserving: Set(urls + currentDesktopURLs),
            fileManager: fileManager
        )
    }

    private static func cacheKey(projectID: String, sourceURL: URL) -> String {
        let values = try? sourceURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let input = [
            projectID,
            sourceURL.standardizedFileURL.path,
            values?.contentModificationDate?.timeIntervalSince1970.description ?? "",
            values?.fileSize?.description ?? "",
        ].joined(separator: "|")
        // Stable FNV-1a keeps cache names filesystem-safe without making the
        // cache identity a security primitive.
        return hash(input)
    }

    private static func hash(_ input: String) -> String {
        var value: UInt64 = 14_695_981_039_346_656_037
        for byte in input.utf8 {
            value ^= UInt64(byte)
            value &*= 1_099_511_628_211
        }
        return String(value, radix: 16)
    }

    private static func isDecodableImage(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary),
              image.width > 0,
              image.height > 0 else {
            return false
        }
        return true
    }

    private static func extractVideoFrame(sourceURL: URL, outputURL: URL) async throws {
        let asset = AVURLAsset(url: sourceURL)
        let duration = try await asset.load(.duration)
        let seconds = duration.isNumeric ? max(0, min(5, duration.seconds * 0.1)) : 0
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // Keep the source's native dimensions. Capping this to 4K made an 8K
        // wallpaper visibly softer than Keira's live AVFoundation renderer.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        let result = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        try writeJPEG(result.image, to: outputURL)
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw SystemWallpaperSynchronizationError.couldNotEncodeImage
        }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw SystemWallpaperSynchronizationError.couldNotEncodeImage
        }
        try (data as Data).write(to: url, options: .atomic)
    }

    @MainActor
    private static func applyDesktopImage(_ imageURL: URL, scaling: WallpaperScaling) throws {
        var protectedURLs: Set<URL> = [imageURL.standardizedFileURL]
        for screen in NSScreen.screens {
            // NSWorkspace's proportional desktop-image modes do not produce
            // precisely the same crop on every macOS/display configuration.
            // Precompose one native-pixel raster per display, then ask AppKit to
            // present it 1:1. This also avoids a low-resolution square Workshop
            // preview being scaled differently behind Keira's live renderer.
            let composedURL = try precomposedDesktopImageURL(
                sourceURL: imageURL,
                screen: screen,
                scaling: scaling
            )
            // Composition can outlast a provider switch during login or wake.
            try Task.checkCancellation()
            guard !NativeWallpaperExtensionPublisher.shouldPreserveAnimatedDesktop else { break }
            try NSWorkspace.shared.setDesktopImageURL(
                composedURL,
                for: screen,
                options: desktopImageOptions(for: .stretch)
            )
            protectedURLs.insert(composedURL.standardizedFileURL)
        }
        protectedURLs.formUnion(currentDesktopImageURLs())
        try? pruneCacheDirectory(
            KEIRAFileSystemPaths.current.systemWallpaperSnapshotsDirectory,
            preserving: protectedURLs
        )
    }

    @MainActor
    private static func precomposedDesktopImageURL(
        sourceURL: URL,
        screen: NSScreen,
        scaling: WallpaperScaling
    ) throws -> URL {
        guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else {
            throw SystemWallpaperSynchronizationError.unreadableImage(sourceURL)
        }

        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value
        let modePixelSize = displayID.flatMap { displayID -> CGSize? in
            guard let mode = CGDisplayCopyDisplayMode(displayID) else { return nil }
            return CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
        }
        let logicalDisplayPixelSize = displayID.map {
            CGSize(width: CGDisplayPixelsWide($0), height: CGDisplayPixelsHigh($0))
        }
        let pixelSize = resolvedDisplayPixelSize(
            displayModePixelSize: modePixelSize,
            screenFrameSize: screen.frame.size,
            backingScaleFactor: screen.backingScaleFactor,
            logicalDisplayPixelSize: logicalDisplayPixelSize
        )
        let pixelWidth = Int(pixelSize.width)
        let pixelHeight = Int(pixelSize.height)

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelWidth, pixelHeight) * 2,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let sourceImage = CGImageSourceCreateThumbnailAtIndex(
            imageSource,
            0,
            thumbnailOptions as CFDictionary
        ) else {
            throw SystemWallpaperSynchronizationError.unreadableImage(sourceURL)
        }

        let cacheDirectory = KEIRAFileSystemPaths.current.systemWallpaperSnapshotsDirectory
        try FileManager.default.createDirectory(
            at: cacheDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let cacheIdentity = fileCacheKey(for: sourceURL)
        let screenIdentity = displayID.map(String.init) ?? "screen"
        let outputURL = cacheDirectory.appendingPathComponent(
            "desktop-\(cacheIdentity)-\(screenIdentity)-\(pixelWidth)x\(pixelHeight)-\(scaling.rawValue).png",
            isDirectory: false
        )
        if FileManager.default.fileExists(atPath: outputURL.path), isDecodableImage(outputURL) {
            return outputURL
        }

        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SystemWallpaperSynchronizationError.couldNotCreateFallback
        }
        context.interpolationQuality = .high
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.draw(
            sourceImage,
            in: destinationRect(
                sourceSize: CGSize(width: sourceImage.width, height: sourceImage.height),
                targetSize: CGSize(width: pixelWidth, height: pixelHeight),
                scaling: scaling
            )
        )
        guard let composedImage = context.makeImage() else {
            throw SystemWallpaperSynchronizationError.couldNotCreateFallback
        }

        try writePNG(composedImage, to: outputURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: outputURL.path
        )
        return outputURL
    }

    /// Chooses physical display pixels when CoreGraphics exposes them. Some
    /// Retina configurations report only logical dimensions through
    /// `CGDisplayPixelsWide/High`, so the display mode must win. The scaled
    /// NSScreen frame is the safest physical fallback for virtual displays and
    /// transient modes where `CGDisplayCopyDisplayMode` is unavailable.
    nonisolated static func resolvedDisplayPixelSize(
        displayModePixelSize: CGSize?,
        screenFrameSize: CGSize,
        backingScaleFactor: CGFloat,
        logicalDisplayPixelSize: CGSize?
    ) -> CGSize {
        let scale = backingScaleFactor.isFinite && backingScaleFactor > 0
            ? max(backingScaleFactor, 1)
            : 1
        let scaledFrameSize = CGSize(
            width: screenFrameSize.width * scale,
            height: screenFrameSize.height * scale
        )
        for candidate in [displayModePixelSize, scaledFrameSize, logicalDisplayPixelSize]
            .compactMap({ $0 }) {
            guard let bounded = boundedPixelSize(candidate) else { continue }
            return bounded
        }
        return CGSize(width: 1, height: 1)
    }

    /// Removes only Keira-owned, stable cache outputs, oldest first. Protected
    /// files remain even when they alone exceed the bound: preserving the image
    /// currently referenced by macOS is more important than satisfying a soft
    /// cache limit during that invocation.
    nonisolated static func pruneCacheDirectory(
        _ directoryURL: URL,
        preserving protectedURLs: Set<URL>,
        maximumFileCount: Int = SystemWallpaperSynchronizer.maximumCacheFileCount,
        maximumByteCount: Int64 = SystemWallpaperSynchronizer.maximumCacheByteCount,
        fileManager: FileManager = .default
    ) throws {
        guard maximumFileCount >= 0, maximumByteCount >= 0 else { return }
        let directoryURL = directoryURL.standardizedFileURL
        guard fileManager.fileExists(atPath: directoryURL.path) else { return }
        let directoryValues = try directoryURL.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true,
              directoryValues.isSymbolicLink != true else {
            throw SystemWallpaperSynchronizationError.invalidSourceURL(directoryURL)
        }

        struct CacheEntry {
            let url: URL
            let byteCount: Int64
            let modificationDate: Date
        }

        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey,
        ]
        let protectedPaths = Set(protectedURLs.map { $0.standardizedFileURL.path })
        var entries: [CacheEntry] = []
        for url in try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: []
        ) {
            let values = try url.resourceValues(forKeys: resourceKeys)
            guard values.isRegularFile == true,
                  values.isSymbolicLink != true else { continue }
            let standardizedURL = url.standardizedFileURL
            let modificationDate = values.contentModificationDate ?? .distantPast
            if isTransientHandoffFilename(url.lastPathComponent),
               !protectedPaths.contains(standardizedURL.path),
               Date().timeIntervalSince(modificationDate) >= staleRendererHandoffAge {
                try fileManager.removeItem(at: standardizedURL)
                continue
            }
            // The stable crash/startup backup is a last-known-good invariant,
            // not an expendable cache entry. It is replaced only after a new
            // validated image has been atomically committed.
            if url.lastPathComponent.lowercased().hasPrefix("backup-current.") {
                continue
            }
            guard isManagedCacheFilename(url.lastPathComponent) else { continue }
            entries.append(CacheEntry(
                url: standardizedURL,
                byteCount: Int64(max(values.fileSize ?? 0, 0)),
                modificationDate: modificationDate
            ))
        }

        var remainingFileCount = entries.count
        var remainingByteCount = entries.reduce(Int64(0)) { partial, entry in
            let (sum, overflow) = partial.addingReportingOverflow(entry.byteCount)
            return overflow ? Int64.max : sum
        }
        guard remainingFileCount > maximumFileCount
                || remainingByteCount > maximumByteCount else { return }

        entries.sort {
            if $0.modificationDate != $1.modificationDate {
                return $0.modificationDate < $1.modificationDate
            }
            return $0.url.lastPathComponent < $1.url.lastPathComponent
        }
        for entry in entries {
            guard remainingFileCount > maximumFileCount
                    || remainingByteCount > maximumByteCount else { break }
            guard !protectedPaths.contains(entry.url.path) else { continue }
            try fileManager.removeItem(at: entry.url)
            remainingFileCount -= 1
            remainingByteCount = max(0, remainingByteCount - entry.byteCount)
        }
    }

    @MainActor
    private static func currentDesktopImageURLs() -> [URL] {
        NSScreen.screens.compactMap {
            NSWorkspace.shared.desktopImageURL(for: $0)?.standardizedFileURL
        }
    }

    nonisolated private static func boundedPixelSize(_ size: CGSize) -> CGSize? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              size.width <= CGFloat(maximumComposedPixelDimension),
              size.height <= CGFloat(maximumComposedPixelDimension),
              size.width * size.height <= CGFloat(maximumComposedPixelCount) else { return nil }
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard width > 0, height > 0,
              width <= maximumComposedPixelDimension,
              height <= maximumComposedPixelDimension,
              Int64(width) * Int64(height) <= maximumComposedPixelCount else {
            return nil
        }
        return CGSize(width: width, height: height)
    }

    nonisolated private static func isManagedCacheFilename(_ filename: String) -> Bool {
        let lowercased = filename.lowercased()
        return (lowercased.hasPrefix("desktop-") && lowercased.hasSuffix(".png"))
            || (lowercased.hasPrefix("rendered-") && lowercased.hasSuffix(".png"))
            || (lowercased.hasPrefix("picture-") && lowercased.hasSuffix(".jpg"))
            || (lowercased.hasPrefix("video-") && lowercased.hasSuffix(".jpg"))
            || (lowercased.hasPrefix("fallback-") && lowercased.hasSuffix(".jpg"))
            || lowercased.hasPrefix("backup-current.")
    }

    nonisolated private static func isTransientHandoffFilename(_ filename: String) -> Bool {
        for (prefix, suffix) in [
            (".scene-first-frame-", ".png"),
            (".video-frame-", ".jpg"),
        ] where filename.hasPrefix(prefix) && filename.hasSuffix(suffix) {
            let start = filename.index(filename.startIndex, offsetBy: prefix.count)
            let end = filename.index(filename.endIndex, offsetBy: -suffix.count)
            return UUID(uuidString: String(filename[start..<end])) != nil
        }
        return false
    }

    static func destinationRect(
        sourceSize: CGSize,
        targetSize: CGSize,
        scaling: WallpaperScaling
    ) -> CGRect {
        guard sourceSize.width > 0, sourceSize.height > 0,
              targetSize.width > 0, targetSize.height > 0 else {
            return CGRect(origin: .zero, size: targetSize)
        }

        let widthScale = targetSize.width / sourceSize.width
        let heightScale = targetSize.height / sourceSize.height
        let outputSize: CGSize = switch scaling {
        case .fill:
            sourceSize.applying(CGAffineTransform(scaleX: max(widthScale, heightScale), y: max(widthScale, heightScale)))
        case .free, .fit:
            sourceSize.applying(CGAffineTransform(scaleX: min(widthScale, heightScale), y: min(widthScale, heightScale)))
        case .stretch:
            targetSize
        case .center:
            sourceSize
        }
        return CGRect(
            x: (targetSize.width - outputSize.width) / 2,
            y: (targetSize.height - outputSize.height) / 2,
            width: outputSize.width,
            height: outputSize.height
        )
    }

    private static func fileCacheKey(for url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let input = [
            url.standardizedFileURL.path,
            values?.contentModificationDate?.timeIntervalSince1970.description ?? "",
            values?.fileSize?.description ?? "",
        ].joined(separator: "|")
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw SystemWallpaperSynchronizationError.couldNotEncodeImage
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw SystemWallpaperSynchronizationError.couldNotEncodeImage
        }
    }

    @MainActor
    static func desktopImageOptions(
        for scaling: WallpaperScaling
    ) -> [NSWorkspace.DesktopImageOptionKey: Any] {
        // AppKit documents scaleProportionallyDown as unsupported for desktop
        // images. Fit therefore uses proportional scaling with clipping off;
        // Fill uses the same scaling with clipping on.
        let (imageScaling, allowsClipping): (NSImageScaling, Bool) = switch scaling {
        case .fill: (.scaleProportionallyUpOrDown, true)
        case .free, .fit: (.scaleProportionallyUpOrDown, false)
        case .stretch: (.scaleAxesIndependently, false)
        case .center: (.scaleNone, false)
        }
        return [
            .imageScaling: NSNumber(value: imageScaling.rawValue),
            .allowClipping: allowsClipping,
            .fillColor: NSColor.black,
        ]
    }
}

enum SystemWallpaperSynchronizationError: LocalizedError {
    case missingSource(String)
    case invalidSourceURL(URL)
    case unreadableImage(URL)
    case frameExtractionFailed(URL)
    case unsupportedKind(WallpaperKind)
    case couldNotCreateFallback
    case couldNotEncodeImage
    case unreadableSnapshot

    var errorDescription: String? {
        switch self {
        case .missingSource(let title):
            "\(title) has no source file to use as the system wallpaper."
        case .invalidSourceURL(let url):
            "\(url.lastPathComponent) is not a safe local wallpaper file."
        case .unreadableImage(let url):
            "\(url.lastPathComponent) is not a readable image."
        case .frameExtractionFailed(let url):
            "Keira could not extract a still frame from \(url.lastPathComponent)."
        case .unsupportedKind(let kind):
            "\(kind.title) projects cannot be synchronized to the macOS system wallpaper."
        case .couldNotCreateFallback:
            "Keira could not create a static fallback for this wallpaper."
        case .couldNotEncodeImage:
            "Keira could not encode the representative wallpaper image."
        case .unreadableSnapshot:
            "Keira could not validate the live wallpaper snapshot."
        }
    }
}
