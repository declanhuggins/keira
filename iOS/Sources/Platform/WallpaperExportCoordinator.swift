import Foundation
import OSLog

struct PreparedWallpaperExport: Sendable {
    enum Payload: Sendable {
        case photo(URL)
        case video(URL)
        case livePhoto(LivePhotoResources)
    }

    let format: WallpaperExportFormat
    let payload: Payload
    let generatedDirectory: URL?

    var shareURLs: [URL] {
        switch payload {
        case .photo(let url), .video(let url): [url]
        case .livePhoto(let resources): [resources.photoURL, resources.pairedVideoURL]
        }
    }

    func removeGeneratedFiles(fileManager: FileManager = .default) throws {
        guard let generatedDirectory else { return }
        let root = AppPaths.exportRoot.standardizedFileURL.path
        let candidate = generatedDirectory.standardizedFileURL.path
        guard candidate.hasPrefix(root + "/") else { return }
        try fileManager.removeItem(at: generatedDirectory)
    }
}

enum WallpaperExportCoordinator {
    enum ExportError: Error, LocalizedError {
        case missingArtwork
        case missingVideo
        case oversizedShortcutOutput

        var errorDescription: String? {
            switch self {
            case .missingArtwork: "This wallpaper has no compatible still artwork to export."
            case .missingVideo: "This wallpaper has no compatible local video to export."
            case .oversizedShortcutOutput: "The rendered wallpaper is too large to pass safely to Shortcuts."
            }
        }
    }

    private static let logger = Logger(
        subsystem: "com.keiraengine.keira.ios",
        category: "WallpaperExport"
    )
    private static let maximumShortcutBytes = 24 * 1_024 * 1_024

    static func prepare(
        project: WallpaperProject,
        format: WallpaperExportFormat,
        crop: WallpaperCrop = .default,
        cropSourceData: Data? = nil
    ) async throws -> PreparedWallpaperExport {
        logger.info("Preparing \(format.rawValue, privacy: .public) export for \(project.id, privacy: .public)")
        switch format {
        case .still:
            guard cropSourceData != nil || project.preferredStillURL.map({ SafeImageLoader.isValidImage(at: $0) }) == true else {
                throw ExportError.missingArtwork
            }
            let directory = try AppPaths.prepareExportSession()
            do {
                let output = directory.appendingPathComponent("wallpaper.jpg")
                if let cropSourceData {
                    try await WallpaperPortraitRenderer.writePortraitJPEG(
                        from: cropSourceData, to: output, crop: crop
                    )
                } else if let source = project.preferredStillURL {
                    try await WallpaperPortraitRenderer.writePortraitJPEG(
                        from: source, to: output, crop: crop
                    )
                }
                return PreparedWallpaperExport(
                    format: format,
                    payload: .photo(output),
                    generatedDirectory: directory
                )
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }

        case .depthHEIC:
            guard cropSourceData != nil || project.preferredStillURL.map({ SafeImageLoader.isValidImage(at: $0) }) == true else {
                throw ExportError.missingArtwork
            }
            let directory = try AppPaths.prepareExportSession()
            do {
                let portrait = directory.appendingPathComponent("depth-source.jpg")
                if let cropSourceData {
                    try await WallpaperPortraitRenderer.writePortraitJPEG(
                        from: cropSourceData, to: portrait, crop: crop
                    )
                } else if let source = project.preferredStillURL {
                    try await WallpaperPortraitRenderer.writePortraitJPEG(
                        from: source, to: portrait, crop: crop
                    )
                }
                let output = directory.appendingPathComponent("wallpaper-depth.heic")
                try await DepthHEICExporter.write(imageAt: portrait, to: output)
                return PreparedWallpaperExport(
                    format: format,
                    payload: .photo(output),
                    generatedDirectory: directory
                )
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }

        case .livePhoto:
            guard project.kind == .video, let source = project.entryURL else {
                throw ExportError.missingVideo
            }
            let directory = try AppPaths.prepareExportSession()
            do {
                let resources = try await LivePhotoBuilder.build(
                    videoURL: source,
                    outputDirectory: directory,
                    crop: crop
                )
                return PreparedWallpaperExport(
                    format: format,
                    payload: .livePhoto(resources),
                    generatedDirectory: directory
                )
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }

        case .motionVideo:
            guard project.kind == .video, let source = project.entryURL else {
                throw ExportError.missingVideo
            }
            return PreparedWallpaperExport(
                format: format,
                payload: .video(source),
                generatedDirectory: nil
            )
        }
    }

    static func saveToPhotos(_ prepared: PreparedWallpaperExport) async throws -> String {
        let identifier: String
        switch prepared.payload {
        case .photo(let url):
            identifier = try await WallpaperPhotoLibrary.savePhoto(fileURL: url)
        case .video(let url):
            identifier = try await WallpaperPhotoLibrary.saveVideo(fileURL: url)
        case .livePhoto(let resources):
            identifier = try await WallpaperPhotoLibrary.saveLivePhoto(resources)
        }
        logger.info("Photos accepted \(prepared.format.rawValue, privacy: .public) export")
        return identifier
    }

    static func renderedShortcutJPEG(
        project: WallpaperProject,
        crop: WallpaperCrop = .default,
        cropSourceData: Data? = nil
    ) async throws -> Data {
        let prepared = try await prepare(
            project: project,
            format: .still,
            crop: crop,
            cropSourceData: cropSourceData
        )
        defer { try? prepared.removeGeneratedFiles() }
        guard case .photo(let url) = prepared.payload,
              let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize,
              size > 0,
              size <= maximumShortcutBytes else {
            throw ExportError.oversizedShortcutOutput
        }
        return try Data(contentsOf: url, options: [.mappedIfSafe])
    }
}
