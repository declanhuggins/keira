import Foundation

actor WallpaperShortcutHandoff {
    static let shared = WallpaperShortcutHandoff()

    enum HandoffError: Error, LocalizedError {
        case invalidImage
        case noPreparedWallpaper

        var errorDescription: String? {
            switch self {
            case .invalidImage:
                "Keira could not prepare a safe wallpaper image for Shortcuts."
            case .noPreparedWallpaper:
                "Open a wallpaper in Keira and tap Set with Shortcuts first."
            }
        }
    }

    private static let maximumBytes = 24 * 1_024 * 1_024

    func store(
        _ data: Data,
        at destination: URL = AppPaths.latestShortcutWallpaper,
        fileManager: FileManager = .default
    ) throws {
        guard !data.isEmpty,
              data.count <= Self.maximumBytes,
              SafeImageLoader.isValidImage(data: data, maximumBytes: Self.maximumBytes) else {
            throw HandoffError.invalidImage
        }

        try AppPaths.prepareShortcutHandoffRoot(
            destination.deletingLastPathComponent(),
            fileManager: fileManager
        )
        try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        var excludedFile = destination
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excludedFile.setResourceValues(values)
    }

    func load(
        from source: URL = AppPaths.latestShortcutWallpaper,
        fileManager: FileManager = .default
    ) throws -> Data {
        guard source.isFileURL,
              fileManager.isReadableFile(atPath: source.path),
              let values = try? source.resourceValues(forKeys: [
                  .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
              ]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize,
              size > 0,
              size <= Self.maximumBytes else {
            throw HandoffError.noPreparedWallpaper
        }
        let data = try Data(contentsOf: source, options: [.mappedIfSafe])
        guard SafeImageLoader.isValidImage(data: data, maximumBytes: Self.maximumBytes) else {
            throw HandoffError.invalidImage
        }
        return data
    }
}
