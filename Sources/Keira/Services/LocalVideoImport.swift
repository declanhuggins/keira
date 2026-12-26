import AVFoundation
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct LocalVideoImport: Sendable {
    static let extensions = ["webm", "mkv", "wmv", "mp4", "mov", "m4v"]
    static var contentTypes: [UTType] { extensions.compactMap { UTType(filenameExtension: $0) } }

    let paths: KeiraFileSystemPaths
    let playback: LocalVideoPlayback

    func install(_ source: URL, rating: WallpaperContentRating) async throws -> Bool {
        let ext = source.pathExtension.lowercased()
        guard Self.extensions.contains(ext) else { throw LocalVideoError.invalid }
        let input = try LocalVideoPlayback.openMovie(source)
        defer { try? input.close() }
        let key = try LocalVideoPlayback.cacheKey(source, input: input)
        let fm = FileManager.default
        let destination = paths.importedWallpapersRoot.appendingPathComponent("Video-\(key)", isDirectory: true)
        if fm.fileExists(atPath: destination.path) { return false }

        let local: URL
        if LocalVideoPlayback.Container(extension: ext) != nil {
            local = try await playback.playableURL(source)
        } else {
            guard let header = try input.read(upToCount: 8), header.count == 8,
                  ["ftyp", "moov", "wide", "mdat", "free"].contains(String(decoding: header.suffix(4), as: UTF8.self))
            else { throw LocalVideoError.invalid }
            local = source
        }

        let staging = paths.applicationSupportRoot.appendingPathComponent("DownloadStaging/\(UUID().uuidString)")
        try LocalVideoPlayback.prepareDirectory(staging)
        defer { try? fm.removeItem(at: staging) }
        let movie = staging.appendingPathComponent("movie.\(local.pathExtension.lowercased())")
        try Task.checkCancellation()
        try fm.copyItem(at: local, to: movie)
        let copy = try LocalVideoPlayback.openMovie(movie)
        try copy.close()
        guard await LocalVideoPlayback.nativeDuration(movie) != nil else { throw LocalVideoError.invalid }
        var project = [
            "title": String(source.deletingPathExtension().lastPathComponent.prefix(256)),
            "type": "Video", "file": movie.lastPathComponent, "contentrating": rating.title
        ]
        let preview = staging.appendingPathComponent("preview.jpg")
        if await Self.preview(movie, to: preview) { project["preview"] = preview.lastPathComponent }
        try JSONEncoder().encode(project).write(to: staging.appendingPathComponent("project.json"), options: .atomic)
        try LocalVideoPlayback.prepareDirectory(paths.importedWallpapersRoot)
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: destination)
        return true
    }

    private static func preview(_ movie: URL, to output: URL) async -> Bool {
        let asset = AVURLAsset(url: movie, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.appliesPreferredTrackTransform = true
        guard let frame = try? await generator.image(at: .zero).image,
              let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, frame, nil)
        return CGImageDestinationFinalize(destination)
    }
}

extension WallpaperStore {
    func importSelectedWallpapers(_ urls: [URL]) {
        let archives = urls.filter(WallpaperSharing.isArchive)
        if !archives.isEmpty { importWallpaperArchives(archives) }
        let urls = urls.filter { !WallpaperSharing.isArchive($0) }
        guard !urls.isEmpty else { return }
        let existingCount = settings.customLibraryRoots.count
        var movies = [URL]()
        for url in urls {
            if !url.hasDirectoryPath && LocalVideoImport.extensions.contains(url.pathExtension.lowercased()) {
                movies.append(url)
            } else {
                settings.addLibraryRoot(url.lastPathComponent.lowercased() == "project.json" ? url.deletingLastPathComponent() : url)
            }
        }
        let imported = settings.customLibraryRoots.count - existingCount
        if imported > 0 || movies.isEmpty { refresh() }
        guard !movies.isEmpty else {
            presentNotice(UserNotice(
                message: imported == 0 ? "Those wallpaper locations are already in your library."
                    : "Imported \(imported) wallpaper location\(imported == 1 ? "" : "s").",
                style: imported == 0 ? .info : .success
            ))
            return
        }
        let prompt = NSAlert()
        prompt.messageText = "Import video wallpapers?"
        prompt.informativeText = "Keira saves a local copy and leaves the originals in place. WebM, MKV or WMV may require conversion with an installed copy of FFmpeg. Choose the content rating for these videos."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        picker.addItems(withTitles: WallpaperContentRating.standardCases.map(\.title))
        picker.setAccessibilityLabel("Video content rating")
        prompt.accessoryView = picker
        prompt.addButton(withTitle: "Import")
        prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn,
              WallpaperContentRating.standardCases.indices.contains(picker.indexOfSelectedItem) else { return }
        let rating = WallpaperContentRating.standardCases[picker.indexOfSelectedItem]
        presentNotice(UserNotice(message: "Preparing video wallpapers…", style: .info))
        Task {
            let importer = LocalVideoImport(paths: .current, playback: .shared)
            var added = 0
            var errors = [String]()
            for movie in movies {
                do {
                    if try await importer.install(movie, rating: rating) { added += 1 }
                } catch { errors.append(error.localizedDescription) }
            }
            if added > 0 {
                if isRefreshing { await refreshAndWait() }
                await refreshAndWait()
            }
            if let issue = errors.first {
                presentNotice(UserNotice(message: "Imported \(added). Couldn’t import \(errors.count). \(issue)", style: .warning))
            } else {
                presentNotice(UserNotice(
                    message: added == 0 ? "Those videos are already in your library."
                        : "Imported \(added) video wallpaper\(added == 1 ? "" : "s").",
                    style: added == 0 ? .info : .success
                ))
            }
        }
    }
}
