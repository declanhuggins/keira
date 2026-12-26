import AVFoundation
import Foundation
import ImageIO
import os

struct VideoVariant: Codable {
    let filename: String
    let fps: Int
    let resolution: CGSize
}

struct VideoEntry: Codable {
    let id: String
    var name: String
    var filename: String
    /// Legacy video entries omit the kind and scaling fields.
    var kind: String? = nil
    /// Fill, Fit, Stretch, or Center. Defaults to aspect fill.
    var scaling: String? = nil
    var horizontalPosition: Double? = nil
    var verticalPosition: Double? = nil
    var zoom: Double? = nil
    var isFlippedHorizontally: Bool? = nil
    var imageFilter: String? = nil
    var imageFilterStrength: Double? = nil
    var tintHex: String? = nil
    var tintStrength: Double? = nil
    var brightness: Double? = nil
    var contrast: Double? = nil
    var saturation: Double? = nil
    var hueShift: Double? = nil
    /// Exact full-quality still published for transition/snapshot recovery.
    var fallbackFilename: String? = nil
    var duration: Double
    var fps: Double
    var resolution: CGSize
    var dateAdded: Date
    var variants: [VideoVariant]?
}

/// The main app owns publication, rollback and deletion. Read only the exact
/// entry that a surface needs. A partially published directory is never an
/// invitation to import a movie, overwrite metadata or remove a generation.
final class VideoLibrary: Sendable {
    static let shared = VideoLibrary(
        documents: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
    )

    private let documents: URL
    private let videosDir: URL
    private let cache = OSAllocatedUnfairLock(initialState: [String: VideoEntry]())

    private struct ActiveSelection: Decodable {
        let schemaVersion: Int
        let entryID: String
    }

    init(documents: URL) {
        self.documents = documents
        self.videosDir = documents.appendingPathComponent("videos", isDirectory: true)
    }

    func entry(for id: String) -> VideoEntry? {
        cache.withLock { $0[id] } ?? refreshEntry(id: id)
    }

    /// Match the publisher's rollback limits. Read the selection and metadata
    /// through file descriptors so a concurrent atomic replacement gives us
    /// either the old or the new file without following any catalog links.
    @discardableResult
    func refreshActiveSelectionEntry() -> VideoEntry? {
        guard let selection = PathSafety.readJSON(
            ActiveSelection.self, in: documents, path: "active-selection.json", limit: 64 * 1_024
        ), selection.schemaVersion == 1 else { return nil }
        return refreshEntry(id: selection.entryID)
    }

    @discardableResult
    func refreshEntry(id: String) -> VideoEntry? {
        guard PathSafety.isValidEntryID(id) else { return nil }
        guard let entry = PathSafety.readJSON(
                  VideoEntry.self, in: documents, path: "videos/\(id)/metadata.json", limit: 1_024 * 1_024
              ),
              entry.id == id,
              entry.kind == nil || entry.kind == "video" || entry.kind == "image" || entry.kind == "scene",
              catalogMediaURL(for: entry) != nil
        else {
            cache.withLock { $0[id] = nil }
            return nil
        }
        cache.withLock { $0[id] = entry }
        return entry
    }

    /// Apple's stored descriptor may predate the most recent publication.
    /// Only its own UUID can bootstrap a surface without a current selection.
    func preferredChoice(fallback: String?) -> String? {
        if let current = refreshActiveSelectionEntry() { return current.id }
        guard let fallback, PathSafety.isValidEntryID(fallback) else { return nil }
        // Leave an unavailable explicit ID bound to its own surface. Passing
        // nil would accidentally opt this request into the single-file fallback.
        refreshEntry(id: fallback)
        return fallback
    }

    func catalogMediaURL(for entry: VideoEntry) -> URL? {
        mediaURL(entry.filename, for: entry.id)
    }

    private func mediaURL(_ filename: String, for id: String) -> URL? {
        guard PathSafety.isValidEntryID(id), PathSafety.isSafeComponent(filename) else { return nil }
        return PathSafety.regularFile("videos/\(id)/\(filename)", in: documents)
    }

    /// Explicit choices stay bound to their own surface. A genuinely
    /// choice-less legacy request can still use its original single movie,
    /// without moving files or promoting an unrelated rollback entry.
    func videoURL(forChoice id: String?) -> URL? {
        if let id {
            guard let entry = entry(for: id) else { return nil }
            return catalogMediaURL(for: entry)
        }
        if let entry = refreshActiveSelectionEntry() {
            return catalogMediaURL(for: entry)
        }
        for ext in ["mp4", "mov", "m4v"] {
            if let url = PathSafety.regularFile("wallpaper.\(ext)", in: documents) { return url }
        }
        return nil
    }

    /// Decode a bounded full-quality fallback owned by this entry. Metadata is
    /// untrusted, so require a safe basename, containment, a regular non-link
    /// file, bounded encoded/pixel sizes, and a complete ImageIO decode.
    func fullQualityFallbackImage(for entry: VideoEntry) -> CGImage? {
        guard let filename = entry.fallbackFilename,
              let imageURL = mediaURL(filename, for: entry.id),
              let values = try? imageURL.resourceValues(forKeys: [.fileSizeKey]),
              let byteCount = values.fileSize,
              byteCount > 0,
              byteCount <= 256 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithURL(imageURL as CFURL, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                  as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0,
              height.intValue > 0,
              width.intValue <= 16_384,
              height.intValue <= 16_384,
              Int64(width.intValue) * Int64(height.intValue) <= 67_108_864
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// Older catalogs can have pre-rendered video variants. A stale or
    /// unsafe variant falls back to the validated original for this entry.
    func bestVariantURL(for id: String, policy: PlaybackPolicy) -> URL? {
        guard let entry = entry(for: id), let original = catalogMediaURL(for: entry) else { return nil }
        guard let variants = entry.variants, !variants.isEmpty else { return original }
        let sorted = variants.sorted { $0.fps > $1.fps }
        let index: Int
        switch policy {
        case .full: index = 0
        case .reduced: index = sorted.count / 2
        case .minimal: index = sorted.count - 1
        case .paused: return original
        }
        return mediaURL(sorted[index].filename, for: id) ?? original
    }

    // MARK: - Thumbnail Generation

    /// Resolve or generate a safe catalog thumbnail alongside an entry's media.
    /// A publisher-provided thumbnail wins whenever it is a contained,
    /// non-symlink regular file that ImageIO can actually decode.
    func generateThumbnail(for entry: VideoEntry) async -> URL? {
        guard let mediaURL = catalogMediaURL(for: entry) else { return nil }
        let directory = mediaURL.deletingLastPathComponent()

        // Publication normally installs this high-quality thumbnail. Validate
        // it instead of blindly trusting fileExists(), and retain it rather
        // than risking a lower-quality or failed regeneration.
        if let existing = validatedThumbnailURL(in: directory) {
            return existing
        }

        let image: CGImage?
        if entry.kind == "image" || entry.kind == "scene" {
            image = imageIOThumbnail(from: mediaURL)
        } else {
            let asset = AVURLAsset(url: mediaURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 960, height: 960)
            do {
                image = try await generator.image(at: .zero).image
            } catch {
                extensionLog("[VideoLibrary] Video thumbnail failed for \(entry.id): \(error)")
                image = makeVideoPlaceholder()
            }
        }

        guard let image else {
            // The publisher may have completed a concurrent thumbnail write
            // while media decoding was in flight.
            return validatedThumbnailURL(in: directory)
        }

        if let generated = writeThumbnailWithoutReplacingExisting(image, in: directory) {
            return generated
        }

        // Image media is itself a safe thumbnail URL after ImageIO successfully
        // decoded it. This keeps a still/Scene choice listed even if the managed
        // directory temporarily refuses a thumbnail write.
        if entry.kind == "image" || entry.kind == "scene" {
            return mediaURL
        }
        return validatedThumbnailURL(in: directory)
    }

    /// Return the publisher thumbnail first, followed by any non-destructive
    /// catalog fallback generated by this extension.
    private func validatedThumbnailURL(in directory: URL) -> URL? {
        guard PathSafety.contained(directory, in: videosDir),
              let values = try? directory.resourceValues(forKeys: [
                  .isDirectoryKey, .isSymbolicLinkKey,
              ]),
              values.isDirectory == true,
              values.isSymbolicLink != true
        else { return nil }

        var candidates = [directory.appendingPathComponent("thumbnail.jpg", isDirectory: false)]
        if let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            candidates.append(contentsOf: contents
                .filter {
                    $0.lastPathComponent.hasPrefix("catalog-thumbnail-")
                        && $0.pathExtension.lowercased() == "jpg"
                }
                .sorted { $0.lastPathComponent < $1.lastPathComponent })
        }

        return candidates.first { isValidatedThumbnail($0, in: directory) }
    }

    private func isValidatedThumbnail(_ url: URL, in directory: URL) -> Bool {
        guard PathSafety.contained(url, in: directory),
              let values = try? url.resourceValues(forKeys: [
                  .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
              ]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let fileSize = values.fileSize,
              fileSize > 0,
              fileSize <= 64 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithURL(url as CFURL, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else { return false }

        // Decode bounded pixels, not just the container header. This catches
        // truncated JPEGs without allocating an untrusted authored resolution.
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) != nil
    }

    private func imageIOThumbnail(from mediaURL: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(mediaURL as CFURL, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 960,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// A failed first-frame extraction should produce a blank catalog tile,
    /// not remove the video choice from both settings catalogs.
    private func makeVideoPlaceholder() -> CGImage? {
        let width = 480
        let height = 270
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(red: 0.055, green: 0.067, blue: 0.09, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.18, green: 0.22, blue: 0.30, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 12))
        return context.makeImage()
    }

    /// Encode completely in memory and create a new managed file without
    /// replacing any existing node. Corrupt files and symlinks are preserved
    /// for explicit repair instead of being followed or deleted here.
    private func writeThumbnailWithoutReplacingExisting(
        _ image: CGImage,
        in directory: URL
    ) -> URL? {
        guard PathSafety.contained(directory, in: videosDir) else { return nil }

        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            encoded,
            "public.jpeg" as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }

        // `thumbnail.jpg` belongs to the publisher. Keep extension-generated
        // fallbacks under a separate name so a placeholder is never mistaken
        // for (or allowed to replace) the authored high-quality preview.
        let outputURL = directory.appendingPathComponent(
            "catalog-thumbnail-\(UUID().uuidString).jpg",
            isDirectory: false
        )
        guard PathSafety.contained(outputURL, in: directory), !nodeExists(at: outputURL) else {
            return validatedThumbnailURL(in: directory)
        }

        do {
            try (encoded as Data).write(to: outputURL, options: [.withoutOverwriting])
        } catch {
            extensionLog("[VideoLibrary] Thumbnail write failed: \(error)")
            return validatedThumbnailURL(in: directory)
        }
        return isValidatedThumbnail(outputURL, in: directory) ? outputURL : nil
    }

    /// fileExists follows symlinks and reports false for a dangling one. Check
    /// both the resolved node and the link itself before choosing a write path.
    private func nodeExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
            || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }
}
