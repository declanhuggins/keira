// SPDX-License-Identifier: MIT
import Foundation
import ImageIO

/// Read only the fields needed from NativeWallpaperExtensionPublisher.EntryMetadata.
/// A publication is an immutable value. Never resolve a ready surface through a
/// newer metadata.json, even when both generations have the same entry ID.
struct PublishedWallpaper: Codable, Sendable, Equatable {
    let id: String
    var filename: String
    var kind: String?
    var fallbackFilename: String?
    var scaling: String?
    var zoom, horizontalPosition, verticalPosition: Double?
    var isFlippedHorizontally: Bool?
    var imageFilter, tintHex: String?
    var imageFilterStrength, tintStrength, brightness, contrast, saturation, hueShift: Double?
    var variants: [Variant]?

    struct Variant: Codable, Sendable, Equatable {
        let filename: String
        let fps: Int
    }

    var isMovie: Bool { kind == nil || kind == "video" }
}

/// All paths are relative to our own container. Neither the host's XPC URLs
/// nor old directory listings grant access to media.
struct PublicationStore: Sendable {
    static let current = Self(documents: .documentsDirectory)
    let documents: URL

    static func validID(_ string: String) -> Bool {
        string.utf8.count == 36 && UUID(uuidString: string) != nil
    }

    private func regular(_ components: [String], limit: Int = .max) -> URL? {
        var node = documents
        for (index, piece) in components.enumerated() {
            guard !piece.isEmpty, piece != ".", piece != "..", piece.utf8.count <= 255,
                  !piece.contains("/"), !piece.contains("\\"), !piece.utf8.contains(0) else { return nil }
            node.appendPathComponent(piece)
            var info = stat()
            guard lstat(node.path, &info) == 0 else { return nil }
            let kind = info.st_mode & S_IFMT
            if index == components.count - 1 {
                guard kind == S_IFREG, info.st_size > 0, info.st_size <= limit else { return nil }
            } else if kind != S_IFDIR { return nil }
        }
        return node
    }

    func read<T: Decodable>(_ type: T.Type, _ path: [String], limit: Int = 65_536) -> T? {
        guard let url = regular(path, limit: limit) else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try? file.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func selected(fallback: String? = nil) -> PublishedWallpaper? {
        struct Selection: Decodable { let entryID: String; let schemaVersion: Int }
        if let selection = read(Selection.self, ["active-selection.json"]),
           selection.schemaVersion == 1, let entry = publication(selection.entryID) { return entry }
        return fallback.flatMap(publication)
    }

    func publication(_ id: String) -> PublishedWallpaper? {
        guard Self.validID(id),
              let entry = read(PublishedWallpaper.self, ["videos", id, "metadata.json"], limit: 1 << 20),
              entry.id == id, entry.isMovie || entry.kind == "image" || entry.kind == "scene",
              media(entry) != nil else { return nil }
        return entry
    }

    var legacyMovie: URL? { regular(["wallpaper.mp4"]) ?? regular(["wallpaper.mov"]) ?? regular(["wallpaper.m4v"]) }

    func media(_ entry: PublishedWallpaper, policy: PlaybackPolicy = .full) -> URL? {
        guard Self.validID(entry.id),
              let original = regular(["videos", entry.id, entry.filename]) else { return nil }
        guard policy == .minimal || policy == .reduced, let variants = entry.variants else { return original }
        let ordered = variants.filter { $0.fps > 0 }.sorted { $0.fps < $1.fps }
        guard !ordered.isEmpty else { return original }
        let target = ordered[policy == .minimal ? 0 : (ordered.count - 1) / 2]
        return regular(["videos", entry.id, target.filename]) ?? original
    }

    func poster(_ entry: PublishedWallpaper, thumbnail: Bool = false) -> URL? {
        guard Self.validID(entry.id) else { return nil }
        var names = [String]()
        if thumbnail { names.append("thumbnail.jpg") }
        if let still = entry.fallbackFilename { names.append(still) }
        if !entry.isMovie { names.append(entry.filename) }
        if !thumbnail { names.append("thumbnail.jpg") }
        for filename in names {
            let limit = (filename == "thumbnail.jpg" ? 64 : 256) << 20
            if let url = regular(["videos", entry.id, filename], limit: limit),
               Self.imageSource(url) != nil { return url }
        }
        return nil
    }

    private static func imageSource(_ url: URL) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let fields = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = fields[kCGImagePropertyPixelWidth] as? Int,
              let h = fields[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(w), (1...16_384).contains(h), w * h <= 1 << 26 else { return nil }
        return source
    }

    func image(_ entry: PublishedWallpaper) -> CGImage? {
        guard let url = poster(entry), let source = Self.imageSource(url) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
