import CryptoKit
import Foundation

enum WorkshopDownloadError: LocalizedError {
    case unsupported, helper, signIn, license, failed, invalid, exists, tooLarge, timeout, assets, dependency

    var errorDescription: String? {
        switch self {
        case .unsupported: "Only individual Scene, Video and Web wallpapers can be downloaded."
        case .helper: "Couldn’t verify or start DepotDownloader. Check your connection and macOS app permissions."
        case .signIn: "Check your Steam account name and reconnect Local Downloads in Steam Workshop settings."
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

/// Optional, separately distributed SteamRE tool. Only fetch on explicit consent.
/// Checksums for the v3.4.0 archives are published in SteamRE/homebrew-tools.
struct WorkshopDownloadHelper: Sendable {
    #if arch(arm64)
    private let architecture = "arm64"
    private let archiveHash = "60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5"
    private let binaryHash = "e5588dff802b7395b22b308ee796dd57bacbbbb2decddb12fd94101cb4f40fa5"
    #else
    private let architecture = "x64"
    private let archiveHash = "3214b689564d73e9342a8a4aef693de6ad3d293801b0f300a4466f60ec75befb"
    private let binaryHash = "8433ea659f93fffb3c0da3400c2fd71393238db35d7780cf5a449fe8b8b10dba"
    #endif
    let paths: KeiraFileSystemPaths

    private var directory: URL {
        paths.applicationSupportRoot.appendingPathComponent("Tools/DepotDownloader-3.4.0-\(architecture)")
    }

    var installed: Bool {
        FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("DepotDownloader").path)
    }

    private func verify(_ url: URL, hash: String, limit: Int) throws {
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size > 0, size <= limit else { throw WorkshopDownloadError.helper }
        let digest = SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
        guard digest.map({ String(format: "%02x", $0) }).joined() == hash else { throw WorkshopDownloadError.helper }
    }

    func executable(allowInstall: Bool) async throws -> URL {
        let fm = FileManager.default
        let binary = directory.appendingPathComponent("DepotDownloader")
        if !installed {
            guard allowInstall else { throw WorkshopDownloadError.helper }
            let root = directory.deletingLastPathComponent()
            try WorkshopDownload.prepareDirectory(root)
            let temporary = root.appendingPathComponent(UUID().uuidString)
            try WorkshopDownload.prepareDirectory(temporary)
            defer { try? fm.removeItem(at: temporary) }
            let url = URL(string: "https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-\(architecture).zip")!
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            config.timeoutIntervalForResource = 180
            let session = URLSession(configuration: config, delegate: ReleaseDelegate(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (archive, response) = try await session.download(from: url)
            defer { try? fm.removeItem(at: archive) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WorkshopDownloadError.helper }
            try verify(archive, hash: archiveHash, limit: 36 * 1024 * 1024)
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", archive.path, temporary.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else { throw WorkshopDownloadError.helper }
            try verify(temporary.appendingPathComponent("DepotDownloader"), hash: binaryHash, limit: 110 * 1024 * 1024)
            try Task.checkCancellation()
            try fm.moveItem(at: temporary, to: directory)
        }
        try verify(binary, hash: binaryHash, limit: 110 * 1024 * 1024)
        return binary.resolvingSymlinksInPath()
    }

    private final class ReleaseDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
                  url.port == nil, url.host == "release-assets.githubusercontent.com"
            else { completionHandler(nil); return }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if max(totalBytesWritten, totalBytesExpectedToWrite) > 36 * 1024 * 1024 { downloadTask.cancel() }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
    }
}

/// The external helper owns its remembered login. Preferences contain only
/// the account name it requires on subsequent launches and a private folder ID.
struct WorkshopDownloadSession: Codable, Equatable, Sendable {
    let name: String
    let id: UUID

    static func validName(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count) && !value.hasPrefix("-") &&
        value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [45, 46, 64, 95].contains($0) }
    }

    func home(in paths: KeiraFileSystemPaths) -> URL {
        paths.applicationSupportRoot.appendingPathComponent("WorkshopLogin/\(id.uuidString)")
    }

    func remove(in paths: KeiraFileSystemPaths) throws {
        let folder = home(in: paths)
        guard folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().path else {
            throw WorkshopDownloadError.invalid
        }
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }
}

struct WorkshopDownload: Sendable {
    enum Phase: Equatable, Sendable {
        case installing, connecting, scan([[Bool]]), downloading(Int?), verifying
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

    func connect(name: String, report: @escaping Report) async throws -> WorkshopDownloadSession {
        guard WorkshopDownloadSession.validName(name) else { throw WorkshopDownloadError.signIn }
        let session = WorkshopDownloadSession(name: name, id: UUID())
        let home = session.home(in: paths)
        let helper = WorkshopDownloadHelper(paths: paths)
        if !helper.installed { await report(.installing) }
        let tool = try await helper.executable(allowInstall: true)
        try Task.checkCancellation()
        let work = paths.applicationSupportRoot.appendingPathComponent("DownloadStaging/\(UUID().uuidString)")
        try Self.prepareDirectory(work)
        defer { try? FileManager.default.removeItem(at: work) }
        try Self.prepareDirectory(home)
        do {
            await report(.connecting)
            try await Self.run(tool: tool, work: work, home: home, operation: .authorize, report: report)
            // A successful scan alone doesn't prove the login was saved or
            // that the supplied account name matches the approved account.
            await report(.verifying)
            try await Self.run(tool: tool, work: work, home: home, operation: .verify(name)) { _ in }
            try Task.checkCancellation()
            return session
        } catch {
            try? session.remove(in: paths)
            throw error
        }
    }

    func download(_ item: SteamWorkshopItem, session: WorkshopDownloadSession,
                  showsMatureContent: Bool, report: @escaping Report) async throws {
        guard Self.supports(item) else { throw WorkshopDownloadError.unsupported }
        let fm = FileManager.default
        let destination = paths.importedWallpapersRoot.appendingPathComponent(item.id)
        guard !fm.fileExists(atPath: destination.path) else { throw WorkshopDownloadError.exists }
        let work = paths.applicationSupportRoot.appendingPathComponent("DownloadStaging/\(UUID().uuidString)")
        try Self.prepareDirectory(work)
        defer { try? fm.removeItem(at: work) }
        let output = work.appendingPathComponent(item.id)
        try Self.checkCapacity(work, bytes: item.fileSize)
        let home = session.home(in: paths)
        guard FileManager.default.fileExists(atPath: home.path) else { throw WorkshopDownloadError.signIn }
        let tool = try await WorkshopDownloadHelper(paths: paths).executable(allowInstall: false)
        try Task.checkCancellation()
        await report(.connecting)
        try await Self.run(tool: tool, work: work, home: home, operation: .download(session.name, item.id), report: report)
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
            await report(.connecting)
            try await Self.run(tool: tool, work: work, home: home, operation: .download(session.name, base.id), report: report)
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

    enum Operation: Equatable, Sendable {
        case authorize, verify(String), download(String, String), assets(String)

        func arguments(root: String) throws -> [String] {
            let common = ["-app", "431960", "-remember-password"]
            let check = ["-manifest-only", "-os", "windows", "-dir", root + "/check"]
            switch self {
            case .authorize: return common + ["-qr"] + check
            case .verify(let name), .download(let name, _), .assets(let name):
                guard WorkshopDownloadSession.validName(name) else { throw WorkshopDownloadError.signIn }
                let login = common + ["-username", name]
                if case .assets = self {
                    return login + ["-os", "windows", "-filelist", root + "/assets.txt",
                                    "-dir", root + "/content", "-validate"]
                }
                guard case .download(_, let id) = self else { return login + check }
                guard WorkshopLinks(id) != nil else { throw WorkshopDownloadError.unsupported }
                return login + ["-pubfile", id, "-dir", root + "/" + id, "-validate"]
            }
        }
    }

    static func run(tool: URL, work: URL, home: URL, operation: Operation, report: @escaping Report) async throws {
        guard home.standardizedFileURL.path == home.resolvingSymlinksInPath().path else { throw WorkshopDownloadError.invalid }
        let profile = #"""
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write* (subpath (param "WORK")) (subpath (param "SESSION")) (literal "/dev/null")
          (subpath "/private/tmp/.dotnet") (regex #"^/private/tmp/[.]coreclr([.][a-zA-Z0-9]+)?(/.*)?$"))
        (deny process-exec)
        (allow process-exec (literal (param "TOOL")))
        """#
        let process = Process()
        let pipe = Pipe()
        let root = work.resolvingSymlinksInPath().path
        process.currentDirectoryURL = work
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        let profileHome = home.path
        process.arguments = ["-D", "WORK=\(root)", "-D", "SESSION=\(profileHome)", "-D", "TOOL=\(tool.path)",
                             "-p", profile, tool.path] + (try operation.arguments(root: root))
        process.environment = ["HOME": profileHome, "CFFIXED_USER_HOME": profileHome, "TMPDIR": root + "/",
                               "DOTNET_EnableDiagnostics": "0", "DOTNET_CLI_HOME": root,
                               "DOTNET_BUNDLE_EXTRACT_BASE_DIR": root + "/extract",
                               "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        // An expired login may prompt for a password. Never supply one.
        let input = Pipe()
        process.standardInput = input
        defer { try? input.fileHandleForWriting.close() }
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let transferring: Bool
        switch operation {
        case .download, .assets: transferring = true
        case .authorize, .verify: transferring = false
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(transferring ? 3600 : 180))
        let loginTimeout = Task {
            try await Task.sleep(for: .seconds(operation == .authorize ? 180 : 30))
            if process.isRunning { process.terminate() }
        }
        defer { loginTimeout.cancel() }
        let timeout = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            if process.isRunning { process.terminate() }
        }
        defer { timeout.cancel() }
        var parser = WorkshopDownloadOutput()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            for try await line in pipe.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                if line.contains("is not available from this account") { throw WorkshopDownloadError.license }
                if let phase = parser.consume(line) {
                    if parser.signedIn { loginTimeout.cancel() }
                    if transferring || !parser.signedIn { await report(phase) }
                    else { await report(.verifying) }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        process.waitUntilExit()
        guard ContinuousClock.now < deadline else { throw WorkshopDownloadError.timeout }
        guard process.terminationStatus == 0, parser.signedIn, !transferring || parser.finished else {
            if operation == .authorize && !parser.sawCode { throw WorkshopDownloadError.helper }
            throw parser.signedIn ? WorkshopDownloadError.failed : WorkshopDownloadError.signIn
        }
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
        let metadata = directory.appendingPathComponent(".DepotDownloader")
        if fm.fileExists(atPath: metadata.path) { try fm.removeItem(at: metadata) }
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

/// Convert only the QR matrix and progress into UI state. Never persist or
/// display raw helper output, account identifiers or Steam login messages.
struct WorkshopDownloadOutput {
    private var rows: [[Bool]]?
    private(set) var sawCode = false
    private(set) var signedIn = false
    private(set) var finished = false

    mutating func consume(_ line: String) -> WorkshopDownload.Phase? {
        if line.contains("sign in with this QR code:") || line.contains("QR code has changed:") {
            rows = []
        } else if let matrix = rows {
            let chars = Array(line)
            guard (42...354).contains(chars.count), chars.count.isMultiple(of: 2),
                  matrix.first.map({ $0.count == chars.count / 2 }) ?? true else { rows = nil; return nil }
            var row: [Bool] = []
            for i in stride(from: 0, to: chars.count, by: 2) {
                guard chars[i] == chars[i + 1], chars[i] == " " || chars[i] == "█" else { rows = nil; return nil }
                row.append(chars[i] == "█")
            }
            rows?.append(row)
            if let complete = rows, complete.count == row.count {
                rows = nil
                sawCode = true
                return .scan(complete)
            }
        } else if line.contains("Got AppInfo for 431960") || line.contains("Using Steam3 suggested CellID") {
            signedIn = true
            return .downloading(nil)
        } else if line.hasPrefix("Total downloaded:") {
            finished = true
        } else if let end = line.prefix(8).firstIndex(of: "%"),
                  let value = Double(line[..<end].trimmingCharacters(in: .whitespaces)), (0...100).contains(value) {
            return .downloading(Int(value))
        }
        return nil
    }
}
