import Foundation

struct ScreenSaverInstaller {
    enum InstallationResult: Equatable {
        case installed
        case updated
        case unchanged
    }

    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func install(sourceURL: URL, destinationURL: URL) throws -> InstallationResult {
        let sourceValues = try sourceURL.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard sourceValues.isDirectory == true, sourceValues.isSymbolicLink != true else {
            throw CocoaError(.fileReadInvalidFileName)
        }

        let destinationExists = fileManager.fileExists(atPath: destinationURL.path)
        if destinationExists,
           fileManager.contentsEqual(atPath: sourceURL.path, andPath: destinationURL.path) {
            return .unchanged
        }

        let destinationDirectory = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: destinationDirectory,
            withIntermediateDirectories: true
        )
        let stagingURL = destinationDirectory.appendingPathComponent(
            ".KEIRA-\(UUID().uuidString).saver",
            isDirectory: true
        )
        defer {
            if fileManager.fileExists(atPath: stagingURL.path) {
                try? fileManager.removeItem(at: stagingURL)
            }
        }

        try fileManager.copyItem(at: sourceURL, to: stagingURL)
        if destinationExists {
            _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stagingURL)
            return .updated
        }
        try fileManager.moveItem(at: stagingURL, to: destinationURL)
        return .installed
    }
}
