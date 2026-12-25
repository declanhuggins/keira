import Foundation

extension WorkshopDownload {
    var sharedAssets: URL {
        paths.applicationSupportRoot.appendingPathComponent("WallpaperEngine/assets", isDirectory: true)
    }

    func installSceneAssets(session: WorkshopDownloadSession, report: @escaping Report) async throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: sharedAssets.path) {
            await report(.verifying)
            try Self.verifySceneAssets(sharedAssets)
            return sharedAssets
        }
        let work = paths.applicationSupportRoot.appendingPathComponent("DownloadStaging/\(UUID().uuidString)")
        try Self.prepareDirectory(work)
        defer { try? fm.removeItem(at: work) }
        try await SteamTransfer.assets.fetch(into: work.appendingPathComponent("content"),
                                             session: session, report: report)
        await report(.verifying)
        try commitSceneAssets(work.appendingPathComponent("content/assets", isDirectory: true))
        return sharedAssets
    }

    static func verifySceneAssets(_ assets: URL) throws {
        try validateTree(assets)
        let fm = FileManager.default
        for name in ["materials", "shaders"] {
            let folder = assets.appendingPathComponent(name, isDirectory: true)
            guard let files = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]),
                  files.contains(where: { file in
                      guard let url = file as? URL,
                            let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                      else { return false }
                      return attrs.isRegularFile == true && (attrs.fileSize ?? 0) > 0
                  }) else { throw WorkshopDownloadError.assets }
        }
    }

    func commitSceneAssets(_ assets: URL) throws {
        try Self.verifySceneAssets(assets)
        try Self.prepareDirectory(sharedAssets.deletingLastPathComponent())
        try Task.checkCancellation()
        // Never overwrite an existing installation, including a user selection.
        try FileManager.default.moveItem(at: assets, to: sharedAssets)
    }
}
