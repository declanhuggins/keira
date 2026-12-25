import CryptoKit
import Foundation
import KeiraSteamArchive

enum SteamTransfer {
    static func network() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 240
        return URLSession(configuration: config, delegate: SteamWorkshopAPISessionDelegate(), delegateQueue: nil)
    }

    case workshop(SteamWorkshopItem)
    case assets

    func fetch(into directory: URL, session: WorkshopDownloadSession, report: @escaping WorkshopDownload.Report) async throws {
        let depot: SteamDepot
        let limit: Int64
        let requested: UInt64?
        switch self {
        case .workshop(let item):
            guard let id = item.manifestID, id != 0, id != .max, let size = item.fileSize,
                  WorkshopDownload.supports(item) else { throw WorkshopDownloadError.invalid }
            depot = .workshop
            requested = id
            limit = size
        case .assets:
            depot = .assets
            requested = nil
            limit = WorkshopDownload.maxBytes
        }
        try Task.checkCancellation()
        await report(.connecting)
        let network = Self.network()
        defer { network.invalidateAndCancel() }
        do {
            let login = try session.login()
            let connection = try await SteamConnection.connect(using: network)
            try await connection.logOn(login)
            let id: UInt64
            if let requested { id = requested }
            else { id = try await connection.assetsManifest() }
            let key = try await connection.depotKey(depot)
            let code = try await connection.requestCode(for: id, depot: depot)
            let hosts = try await connection.servers()
            connection.close()
            let cdn = SteamCDN(network: network, login: login, depot: depot, hosts: hosts)
            await report(.downloading(nil))
            let archive = try await cdn.get("manifest/\(id)/5/\(code)", limit: 8 << 20)
            let plan = try SteamManifest(archive.steamExpanded(SteamZIP, limit: 16 << 20),
                                         depot: depot, id: id, key: key, limit: limit)
            try WorkshopDownload.checkCapacity(directory.deletingLastPathComponent(), bytes: plan.bytes)
            try await Self.write(plan, into: directory, report: report) { chunk in
                let hash = chunk.digest.map { String(format: "%02x", $0) }.joined()
                let data = try await cdn.get("chunk/\(hash)", limit: chunk.compressed)
                return try chunk.decode(data, key: key)
            }
        } catch let error as WorkshopDownloadError { throw error }
        catch {
            try Task.checkCancellation()
            // Never surface an authenticated URL or raw transport diagnostics.
            throw (error as? URLError)?.code == .timedOut ? WorkshopDownloadError.timeout : .failed
        }
    }

    /// Bound both in-flight requests and buffered results. Commit chunks in
    /// manifest order so even multi-gigabyte videos can be hashed as we go.
    static func write(_ plan: SteamManifest, into directory: URL, report: @escaping WorkshopDownload.Report,
                      load: @escaping @Sendable (SteamManifest.Chunk) async throws -> Data) async throws {
        let chunks = plan.files.flatMap(\.chunks)
        var index = 0
        var written: Int64 = 0
        var percent = -1
        var pending = [Int: Data]()
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            for i in 0..<min(4, chunks.count) {
                group.addTask { (i, try await load(chunks[i])) }
            }
            for file in plan.files {
                try Task.checkCancellation()
                let url = directory.appendingPathComponent(file.path, isDirectory: false)
                try WorkshopDownload.prepareDirectory(url.deletingLastPathComponent())
                let handle = try WallpaperZIP.createFile(url)
                defer { try? handle.close() }
                var hash = Insecure.SHA1()
                for chunk in file.chunks {
                    while pending[index] == nil {
                        guard let (i, data) = try await group.next() else { throw WorkshopDownloadError.invalid }
                        pending[i] = data
                    }
                    try Task.checkCancellation()
                    guard let data = pending.removeValue(forKey: index), data.count == chunk.size else {
                        throw WorkshopDownloadError.invalid
                    }
                    let next = index + 4
                    if next < chunks.count { group.addTask { (next, try await load(chunks[next])) } }
                    index += 1
                    hash.update(data: data)
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    let progress = Int(written * 100 / plan.bytes)
                    if progress != percent {
                        percent = progress
                        await report(.downloading(percent))
                    }
                }
                guard hash.finalize().elementsEqual(file.digest) else { throw WorkshopDownloadError.invalid }
            }
        }
    }
}

private actor SteamCDN {
    let network: URLSession
    let login: SteamConnection.Login
    let depot: SteamDepot
    let hosts: [String]
    private var tokens: [String: Task<String, Error>] = [:]
    private let deadline = ContinuousClock.now.advanced(by: .seconds(3600))

    init(network: URLSession, login: SteamConnection.Login, depot: SteamDepot, hosts: [String]) {
        self.network = network
        self.login = login
        self.depot = depot
        self.hosts = hosts
    }

    func get(_ path: String, limit: Int) async throws -> Data {
        for host in hosts {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw WorkshopDownloadError.timeout }
            let base = "https://\(host)/depot/\(depot.rawValue)/\(path)"
            do {
                // Some caches request a host-specific token. Share the lookup
                // among concurrent requests and never send it to a different host.
                var token = tokens[host]
                for _ in 0..<2 {
                    var suffix = ""
                    if let token {
                        let query = try await withTaskCancellationHandler { try await token.value }
                            onCancel: { token.cancel() }
                        suffix = query.hasPrefix("?") ? query : "?" + query
                    }
                    guard let url = URL(string: base + suffix), url.host == host else { throw WorkshopDownloadError.failed }
                    let (temp, response) = try await network.download(from: url, delegate: SizeLimit(limit))
                    defer { try? FileManager.default.removeItem(at: temp) }
                    guard let http = response as? HTTPURLResponse, http.url == url else { break }
                    if http.statusCode == 403 && token == nil {
                        if tokens[host] == nil {
                            tokens[host] = Task { [network, login, depot] in
                                let connection = try await SteamConnection.connect(using: network)
                                defer { connection.close() }
                                try await connection.logOn(login)
                                return try await connection.token(for: host, depot: depot)
                            }
                        }
                        token = tokens[host]
                        continue
                    }
                    guard http.statusCode == 200, let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size > 0, size <= limit else { break }
                    return try Data(contentsOf: temp)
                }
            } catch { try Task.checkCancellation() }
        }
        throw WorkshopDownloadError.failed
    }

    private final class SizeLimit: NSObject, URLSessionDownloadDelegate {
        let limit: Int
        init(_ limit: Int) { self.limit = limit }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if max(totalBytesWritten, totalBytesExpectedToWrite) > limit { downloadTask.cancel() }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
    }
}
