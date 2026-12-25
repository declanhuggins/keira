import Foundation

enum WorkshopDownloadError: LocalizedError {
    case unsupported, keychain, signIn, license, failed, invalid, exists, tooLarge, timeout, assets, dependency

    var errorDescription: String? {
        switch self {
        case .unsupported: "Only individual Scene, Video and Web wallpapers can be downloaded."
        case .keychain: "Keira couldn’t access your Steam sign-in in Keychain."
        case .signIn: "Reconnect Local Downloads in Steam Workshop settings and approve the sign-in with Steam Guard."
        case .license: "Steam denied access. Use an account that owns Wallpaper Engine."
        case .failed: "Steam couldn’t download this item. Check your connection and that your account owns Wallpaper Engine."
        case .invalid: "The downloaded project was incomplete or didn’t match this wallpaper."
        case .exists: "This wallpaper is already on disk. Refresh your library to see it."
        case .tooLarge: "This wallpaper exceeds the download limit or available storage."
        case .timeout: "The download timed out. Try again."
        case .assets: "The shared assets are incomplete. Choose a verified Wallpaper Engine assets folder in Scene settings."
        case .dependency: "This preset needs an unavailable or unsupported base wallpaper. Check the required items on its Workshop page."
        }
    }
}

/// Only the account name and a Keychain reference belong in preferences.
/// Older sessions refer to a private helper directory. Never read its secrets.
struct WorkshopDownloadSession: Codable, Equatable, Sendable {
    let name: String
    let id: UUID
    private let version: Int?
    var isLegacy: Bool { version != 1 }

    init(name: String, id: UUID) {
        self.name = name
        self.id = id
        version = 1
    }

    private var keychain: SteamKeychainItem {
        SteamKeychainItem(service: "com.keiraengine.steam-downloads", account: id.uuidString)
    }

    func save(_ token: Data) throws {
        do { try keychain.save(token) } catch { throw WorkshopDownloadError.keychain }
    }

    func login() throws -> SteamConnection.Login {
        guard !isLegacy, Self.validName(name) else { throw WorkshopDownloadError.signIn }
        let token: Data?
        do { token = try keychain.read() } catch { throw WorkshopDownloadError.keychain }
        guard let token, (1...4096).contains(token.count) else { throw WorkshopDownloadError.signIn }
        return .init(name: name, token: token)
    }

    static func validName(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && !value.hasPrefix("-") &&
        value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [45, 46, 64, 95].contains($0) }
    }

    func home(in paths: KeiraFileSystemPaths) -> URL {
        paths.applicationSupportRoot.appendingPathComponent("WorkshopLogin/\(id.uuidString)")
    }

    func remove(in paths: KeiraFileSystemPaths) throws {
        if !isLegacy {
            do { try keychain.delete() } catch { throw WorkshopDownloadError.keychain }
            return
        }
        let folder = home(in: paths)
        guard folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().path else {
            throw WorkshopDownloadError.invalid
        }
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }
}

struct WorkshopDownload: Sendable {
    enum Phase: Equatable, Sendable {
        case connecting, scan(String), downloading(Int?), verifying
    }
    typealias Report = @Sendable (Phase) async -> Void
    let paths: KeiraFileSystemPaths
    static let maxBytes: Int64 = 8 * 1024 * 1024 * 1024

    static func supports(_ item: SteamWorkshopItem) -> Bool {
        !item.isCollection && WorkshopLinks(item.id) != nil &&
        item.consumerAppID == SteamWorkshopAPIClient.wallpaperEngineAppID &&
        ["Scene", "Video", "Web"].contains(item.wallpaperType) &&
        !item.tags.contains(where: { $0.lowercased() == "application" })
    }

    static func prepareDirectory(_ url: URL) throws {
        guard url.standardizedFileURL.resolvingSymlinksInPath().path == url.standardizedFileURL.path else {
            throw WorkshopDownloadError.invalid
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    func connect(report: @escaping Report) async throws -> WorkshopDownloadSession {
        let network = SteamTransfer.network()
        defer { network.invalidateAndCancel() }
        await report(.connecting)
        do {
            let connection = try await SteamConnection.connect(using: network)
            defer { connection.close() }
            let login = try await connection.authorize { url in await report(.scan(url)) }
            await report(.verifying)
            try Task.checkCancellation()
            try await connection.logOn(login)
            _ = try await connection.depotKey(.assets)
            let session = WorkshopDownloadSession(name: login.name, id: UUID())
            try Task.checkCancellation()
            try session.save(login.token)
            return session
        } catch let error as WorkshopDownloadError { throw error }
        catch {
            try Task.checkCancellation()
            throw WorkshopDownloadError.failed
        }
    }

    func download(_ item: SteamWorkshopItem, session: WorkshopDownloadSession,
                  showsMatureContent: Bool, report: @escaping Report) async throws {
        guard Self.supports(item), item.isVisible(showsMatureContent: showsMatureContent) else {
            throw WorkshopDownloadError.unsupported
        }
        let fm = FileManager.default
        let destination = paths.importedWallpapersRoot.appendingPathComponent(item.id)
        guard !fm.fileExists(atPath: destination.path) else { throw WorkshopDownloadError.exists }
        let work = paths.applicationSupportRoot.appendingPathComponent("DownloadStaging/\(UUID().uuidString)")
        try Self.prepareDirectory(work)
        defer { try? fm.removeItem(at: work) }
        let output = work.appendingPathComponent(item.id)
        try Self.checkCapacity(work, bytes: item.fileSize)
        try await SteamTransfer.workshop(item).fetch(into: output, session: session, report: report)
        try Task.checkCancellation()
        await report(.verifying)
        let kind = WallpaperKind(projectType: item.wallpaperType)
        let preset = try WorkshopPreset.inspect(output, id: item.id, kind: kind)
        var dependency: SteamWorkshopItem?
        if let preset {
            let base = try await SteamWorkshopAPIClient().publicDetails([preset.id]).first
            guard let base, let size = base.fileSize, let presetSize = item.fileSize,
                  size <= Self.maxBytes - presetSize,
                  preset.accepts(base, showsMatureContent: showsMatureContent)
            else { throw WorkshopDownloadError.dependency }
            try Self.checkCapacity(work, bytes: size)
            try Task.checkCancellation()
            try await SteamTransfer.workshop(base).fetch(into: work.appendingPathComponent(base.id),
                                                         session: session, report: report)
            try Task.checkCancellation()
            await report(.verifying)
            try preset.materialize()
            dependency = base
        }
        try commit(output, id: item.id, kind: kind, receipt: WorkshopReceipt(item: item, dependency: dependency))
    }

    static func checkCapacity(_ work: URL, bytes: Int64?) throws {
        let free = try work.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        guard let bytes, bytes > 0, bytes <= maxBytes,
              Int64(free ?? 0) > bytes + 256 * 1024 * 1024 else { throw WorkshopDownloadError.tooLarge }
    }

    static func validateTree(_ directory: URL) throws {
        let fm = FileManager.default
        guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().path,
              try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw WorkshopDownloadError.invalid
        }
        var bytes: Int64 = 0
        var count = 0
        var folders = [(directory, 0)]
        while let (folder, depth) = folders.popLast() {
            try Task.checkCancellation()
            guard depth < 48 else { throw WorkshopDownloadError.tooLarge }
            for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                count += 1
                guard count <= 20_000 else { throw WorkshopDownloadError.tooLarge }
                let attrs = try fm.attributesOfItem(atPath: url.path)
                let type = attrs[.type] as? FileAttributeType
                if type == .typeDirectory { folders.append((url, depth + 1)); continue }
                guard type == .typeRegular, (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
                      let size = (attrs[.size] as? NSNumber)?.int64Value, size >= 0, size <= Self.maxBytes - bytes,
                      url.lastPathComponent.lowercased() != "project.json" || size <= 16 * 1024 * 1024
                else { throw WorkshopDownloadError.invalid }
                bytes += size
            }
        }
    }

    func commit(_ directory: URL, id: String, kind: WallpaperKind, receipt: WorkshopReceipt? = nil) throws {
        let fm = FileManager.default
        guard WorkshopLinks(id) != nil, directory.lastPathComponent == id else { throw WorkshopDownloadError.invalid }
        try Self.validateTree(directory)
        let project = try ProjectParser().parse(directoryURL: directory, mode: .playbackBootstrap)
        guard project.workshopID == id, project.kind == kind, [.scene, .web, .video].contains(kind),
              project.canApply, let entry = kind == .scene ? project.scenePackageURL : project.entryURL,
              let entrySize = try entry.resourceValues(forKeys: [.fileSizeKey]).fileSize, entrySize > 0
        else { throw WorkshopDownloadError.invalid }
        try Self.prepareDirectory(paths.importedWallpapersRoot)
        let destination = paths.importedWallpapersRoot.appendingPathComponent(id)
        guard !fm.fileExists(atPath: destination.path) else { throw WorkshopDownloadError.exists }
        try Task.checkCancellation()
        // Binding to the staged directory's file number prevents stale receipts
        // from identifying a later manual import with the same Workshop ID.
        try receipt?.save(for: directory, paths: paths)
        try fm.moveItem(at: directory, to: destination)
    }
}
