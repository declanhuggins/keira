import Photos
import OSLog

enum WallpaperPhotoAuthorization: Equatable, Sendable {
    case needsPermission
    case allowed
    case blocked
}

enum WallpaperPhotoLibraryError: Error, LocalizedError {
    case permissionDenied
    case invalidResource
    case unsupportedResource
    case unavailableAsset
    case creationFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "Allow Keira to add wallpapers to Photos, then try again."
        case .invalidResource: "The prepared wallpaper file is missing or unreadable."
        case .unsupportedResource: "Photos cannot import this prepared wallpaper format."
        case .unavailableAsset: "Photos did not create the wallpaper asset."
        case .creationFailed(let message): "Photos could not save the wallpaper: \(message)"
        }
    }
}

enum WallpaperPhotoLibrary {
    private static let logger = Logger(
        subsystem: "com.keiraengine.keira.ios",
        category: "WallpaperPhotoLibrary"
    )

    static var authorization: WallpaperPhotoAuthorization {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .notDetermined: .needsPermission
        case .authorized, .limited: .allowed
        case .denied, .restricted: .blocked
        @unknown default: .blocked
        }
    }

    @discardableResult
    static func requestAccess() async throws -> WallpaperPhotoAuthorization {
        switch authorization {
        case .allowed:
            return .allowed
        case .blocked:
            throw WallpaperPhotoLibraryError.permissionDenied
        case .needsPermission:
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                logger.notice("Add-only Photos authorization was not granted")
                throw WallpaperPhotoLibraryError.permissionDenied
            }
            logger.info("Add-only Photos authorization granted")
            return .allowed
        }
    }

    static func savePhoto(fileURL: URL) async throws -> String {
        try validateResource(at: fileURL)
        guard supports([.photo]) else {
            throw WallpaperPhotoLibraryError.unsupportedResource
        }
        try await requestAccess()
        var localIdentifier: String?
        do {
            try await PHPhotoLibrary.shared().performChanges {
                // Use PhotoKit's dedicated image-file transaction. It lets Photos
                // decode and register JPEG/HEIC metadata as one image asset and is
                // more reliable than manually attaching a generic photo resource.
                localIdentifier = PHAssetChangeRequest
                    .creationRequestForAssetFromImage(atFileURL: fileURL)?
                    .placeholderForCreatedAsset?
                    .localIdentifier
            }
        } catch {
            logger.error("Photo save failed: \(error.localizedDescription, privacy: .public)")
            throw WallpaperPhotoLibraryError.creationFailed(error.localizedDescription)
        }
        guard let localIdentifier else { throw WallpaperPhotoLibraryError.unavailableAsset }
        return localIdentifier
    }

    static func saveVideo(fileURL: URL) async throws -> String {
        try validateResource(at: fileURL)
        guard supports([.video]) else {
            throw WallpaperPhotoLibraryError.unsupportedResource
        }
        try await requestAccess()
        var localIdentifier: String?
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(
                    with: .video,
                    fileURL: fileURL,
                    options: creationOptions(for: fileURL)
                )
                localIdentifier = request.placeholderForCreatedAsset?.localIdentifier
            }
        } catch {
            logger.error("Video save failed: \(error.localizedDescription, privacy: .public)")
            throw WallpaperPhotoLibraryError.creationFailed(error.localizedDescription)
        }
        guard let localIdentifier else { throw WallpaperPhotoLibraryError.unavailableAsset }
        return localIdentifier
    }

    static func saveLivePhoto(_ resources: LivePhotoResources) async throws -> String {
        try validateResource(at: resources.photoURL)
        try validateResource(at: resources.pairedVideoURL)
        guard supports([.photo, .pairedVideo]) else {
            throw WallpaperPhotoLibraryError.unsupportedResource
        }
        try await requestAccess()
        var localIdentifier: String?
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(
                    with: .photo,
                    fileURL: resources.photoURL,
                    options: creationOptions(for: resources.photoURL)
                )
                request.addResource(
                    with: .pairedVideo,
                    fileURL: resources.pairedVideoURL,
                    options: creationOptions(for: resources.pairedVideoURL)
                )
                localIdentifier = request.placeholderForCreatedAsset?.localIdentifier
            }
        } catch {
            logger.error("Live Photo save failed: \(error.localizedDescription, privacy: .public)")
            throw WallpaperPhotoLibraryError.creationFailed(error.localizedDescription)
        }
        guard let localIdentifier else { throw WallpaperPhotoLibraryError.unavailableAsset }
        return localIdentifier
    }

    private static func creationOptions(for url: URL) -> PHAssetResourceCreationOptions {
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = url.lastPathComponent
        return options
    }

    private static func supports(_ types: [PHAssetResourceType]) -> Bool {
        PHAssetCreationRequest.supportsAssetResourceTypes(
            types.map { NSNumber(value: $0.rawValue) }
        )
    }

    private static func validateResource(at url: URL) throws {
        guard url.isFileURL,
              FileManager.default.isReadableFile(atPath: url.path),
              let values = try? url.resourceValues(forKeys: [
                  .isRegularFileKey,
                  .isSymbolicLinkKey,
                  .fileSizeKey,
              ]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              (values.fileSize ?? 0) > 0 else {
            throw WallpaperPhotoLibraryError.invalidResource
        }
    }

}
