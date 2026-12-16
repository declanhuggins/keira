import Darwin
import Foundation
import ImageIO

/// Standalone copy of Keira's app-side writer for consumers that stage the
/// screen-saver module independently. Keep its schema in sync with
/// `Sources/KEIRA/Services/ScreenSaverHandoffWriter.swift`.
struct ScreenSaverHandoffWriter: Sendable {
    static let schemaVersion = 1

    private struct Document: Encodable {
        let schemaVersion: Int
        let kind: String
        let sourcePath: String
        let fallbackSourcePath: String?
        let scaling: String
        let updatedAt: Date
    }

    let fileURL: URL
    let fallbackFileURL: URL?

    init(fileURL: URL? = nil, fallbackFileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            self.fallbackFileURL = fallbackFileURL
        } else {
            self.fileURL = Self.defaultFileURL
            self.fallbackFileURL = nil
        }
    }

    static var defaultFileURL: URL {
        let preferred = applicationSupportDirectory.appendingPathComponent("Keira", isDirectory: true)
        let legacy = applicationSupportDirectory.appendingPathComponent("KEIRA", isDirectory: true)
        let useLegacy = !FileManager.default.fileExists(atPath: preferred.path)
            && FileManager.default.fileExists(atPath: legacy.path)
        return (useLegacy ? legacy : preferred)
            .appendingPathComponent("ScreenSaver", isDirectory: true)
            .appendingPathComponent("active-wallpaper.json", isDirectory: false)
    }

    private static var applicationSupportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    func write(kind: WallpaperKind, sourceURL: URL, scaling: WallpaperScaling) throws {
        guard kind == .image || kind == .video else {
            throw CocoaError(.fileWriteUnsupportedScheme)
        }
        try write(
            presentationKind: kind,
            sourceURL: sourceURL,
            fallbackSourceURL: nil,
            scaling: scaling
        )
    }

    func write(
        project: WallpaperProject,
        scaling: WallpaperScaling,
        representativeImageURL: URL? = nil
    ) throws {
        switch project.kind {
        case .image:
            guard let entryURL = project.entryURL else { throw CocoaError(.fileNoSuchFile) }
            try write(
                presentationKind: .image,
                sourceURL: entryURL,
                fallbackSourceURL: nil,
                scaling: scaling
            )
        case .video:
            guard let entryURL = project.entryURL else { throw CocoaError(.fileNoSuchFile) }
            try write(
                presentationKind: .video,
                sourceURL: entryURL,
                fallbackSourceURL: Self.validatedPreviewImageURL(representativeImageURL)
                    ?? Self.validatedPreviewImageURL(project.previewURL),
                scaling: scaling
            )
        case .scene, .web:
            guard let representativeImageURL else { throw CocoaError(.fileNoSuchFile) }
            try write(
                presentationKind: .image,
                sourceURL: representativeImageURL,
                fallbackSourceURL: nil,
                scaling: scaling
            )
        case .application, .unknown:
            throw CocoaError(.fileWriteUnsupportedScheme)
        }
    }

    private func write(
        presentationKind: WallpaperKind,
        sourceURL: URL,
        fallbackSourceURL: URL?,
        scaling: WallpaperScaling
    ) throws {
        try Self.validateSource(sourceURL)
        if let fallbackSourceURL {
            try Self.validateSource(fallbackSourceURL)
        }
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )

        let document = Document(
            schemaVersion: Self.schemaVersion,
            kind: presentationKind.rawValue,
            sourcePath: sourceURL.standardizedFileURL.path,
            fallbackSourcePath: fallbackSourceURL?.standardizedFileURL.path,
            scaling: scaling.rawValue,
            updatedAt: Date()
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.writeAtomically(encoder.encode(document), to: fileURL)
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
        if let fallbackFileURL,
           FileManager.default.fileExists(atPath: fallbackFileURL.path) {
            try FileManager.default.removeItem(at: fallbackFileURL)
        }
    }

    private static func validateSource(_ sourceURL: URL) throws {
        guard sourceURL.isFileURL, sourceURL.path.hasPrefix("/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
    }

    private static func validatedPreviewImageURL(_ sourceURL: URL?) -> URL? {
        guard let sourceURL,
              (try? validateSource(sourceURL)) != nil,
              let source = CGImageSourceCreateWithURL(sourceURL as CFURL, [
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
              image.height > 0 else { return nil }
        return sourceURL.standardizedFileURL
    }

    private static func writeAtomically(_ data: Data, to destinationURL: URL) throws {
        let temporaryURL = destinationURL.deletingLastPathComponent().appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp",
            isDirectory: false
        )
        guard FileManager.default.createFile(
            atPath: temporaryURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }

        do {
            let handle = try FileHandle(forWritingTo: temporaryURL)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            let result = temporaryURL.withUnsafeFileSystemRepresentation { sourcePath in
                destinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                    guard let sourcePath, let destinationPath else { return EINVAL }
                    return Darwin.rename(sourcePath, destinationPath)
                }
            }
            guard result == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }
}
