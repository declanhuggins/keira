import Foundation

extension WorkshopDownload {
    var sharedAssets: URL {
        paths.applicationSupportRoot.appendingPathComponent("WallpaperEngine/assets", isDirectory: true)
    }

    // DepotDownloader's -filelist syntax uses a "regex:" prefix. Match the
    // depot-relative top-level assets folder with either path separator.
    // The top-level datasets directory holds editor inference models. Scene
    // playback consumes exported artwork and does not run those models.
    static let assetsFilter = #"regex:(?i)^assets[\\/](?!datasets[\\/]).+"#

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
        try Self.checkCapacity(work, bytes: 512 * 1024 * 1024)
        let home = session.home(in: paths)
        guard fm.fileExists(atPath: home.path) else { throw WorkshopDownloadError.signIn }
        let tool = try await WorkshopDownloadHelper(paths: paths).executable(allowInstall: false)
        try Self.assetsFilter.write(to: work.appendingPathComponent("assets.txt"), atomically: true, encoding: .utf8)
        try Task.checkCancellation()
        await report(.connecting)
        try await Self.run(tool: tool, work: work, home: home, operation: .assets(session.name), report: report)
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
