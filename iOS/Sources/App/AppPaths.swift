import Foundation

enum AppPaths {
    static let applicationSupportRoot: URL = {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return supportDirectory(in: base)
    }()

    static func supportDirectory(in base: URL, fileManager: FileManager = .default) -> URL {
        let current = base.appendingPathComponent("Keira", isDirectory: true)
        // Keep existing imports and pending exports together on case-sensitive volumes.
        guard !fileManager.fileExists(atPath: current.path) else { return current }
        let legacy = base.appendingPathComponent("KEIRA", isDirectory: true)
        guard let values = try? legacy.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink == false else { return current }
        return legacy
    }

    static let workshopRoot = applicationSupportRoot
        .appendingPathComponent("Workshop", isDirectory: true)
        .appendingPathComponent("431960", isDirectory: true)

    static let standaloneLibraryRoot = applicationSupportRoot
        .appendingPathComponent("Library", isDirectory: true)

    static let workshopPreviewRoot = standaloneLibraryRoot
        .appendingPathComponent("WorkshopPreviews", isDirectory: true)

    static let exportRoot = applicationSupportRoot
        .appendingPathComponent("Exports", isDirectory: true)

    static let shortcutHandoffRoot = applicationSupportRoot
        .appendingPathComponent("ShortcutHandoff", isDirectory: true)

    static let latestShortcutWallpaper = shortcutHandoffRoot
        .appendingPathComponent("latest-wallpaper.jpg", isDirectory: false)

    static func prepareShortcutHandoffRoot(
        _ root: URL = shortcutHandoffRoot,
        fileManager: FileManager = .default
    ) throws {
        try fileManager.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let values = try root.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        var excludedRoot = root
        var backupValues = URLResourceValues()
        backupValues.isExcludedFromBackup = true
        try excludedRoot.setResourceValues(backupValues)
    }

    static func prepareExportSession(
        in root: URL = exportRoot,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) throws -> URL {
        try prepareExportRoot(root, fileManager: fileManager)
        try pruneExportSessions(in: root, fileManager: fileManager, now: now)
        let session = root.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try fileManager.createDirectory(
            at: session,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        var excludedSession = session
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excludedSession.setResourceValues(values)
        return session
    }

    static func pruneExportSessions(
        in root: URL = exportRoot,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) throws {
        try prepareExportRoot(root, fileManager: fileManager)
        let children = try fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: []
        )
        let expiration = now.addingTimeInterval(-24 * 60 * 60)
        let ordered = children.sorted { lhs, rhs in
            let leftValues = try? lhs.resourceValues(forKeys: [.contentModificationDateKey])
            let rightValues = try? rhs.resourceValues(forKeys: [.contentModificationDateKey])
            let left = leftValues?.contentModificationDate ?? .distantPast
            let right = rightValues?.contentModificationDate ?? .distantPast
            return left > right
        }
        for (index, child) in ordered.enumerated() {
            let values = try child.resourceValues(forKeys: [
                .contentModificationDateKey, .isDirectoryKey, .isSymbolicLinkKey,
            ])
            let expired = (values.contentModificationDate ?? .distantPast) < expiration
            if values.isSymbolicLink == true || values.isDirectory != true || expired || index >= 8 {
                try fileManager.removeItem(at: child)
            }
        }
    }

    private static func prepareExportRoot(_ root: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let values = try root.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        var excludedRoot = root
        var backupValues = URLResourceValues()
        backupValues.isExcludedFromBackup = true
        try excludedRoot.setResourceValues(backupValues)
    }

    static func prepareStandaloneLibrary(fileManager: FileManager = .default) throws {
        for directory in [standaloneLibraryRoot, workshopPreviewRoot] {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let values = try directory.resourceValues(forKeys: [
                .isDirectoryKey, .isSymbolicLinkKey,
            ])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            try fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
            var excludedDirectory = directory
            var backupValues = URLResourceValues()
            backupValues.isExcludedFromBackup = true
            try excludedDirectory.setResourceValues(backupValues)
        }
    }
}
