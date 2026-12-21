import Darwin
import Foundation

public enum CompanionSyncError: Error, Equatable, LocalizedError, Sendable {
    case invalidEndpoint(String)
    case invalidToken
    case invalidResponse
    case httpStatus(Int)
    case invalidManifest(String)
    case unsafeFilePath(String)
    case changedDuringSync(itemID: String)
    case fileSizeMismatch(path: String, expected: Int64, actual: Int64)
    case filesystemFailure(String)
    case transportFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let reason):
            "The companion address is not allowed: \(reason)"
        case .invalidToken:
            "The pairing token must contain 20–256 visible ASCII characters."
        case .invalidResponse:
            "The companion returned a non-HTTP response."
        case .httpStatus(let status):
            "The companion returned HTTP status \(status)."
        case .invalidManifest(let reason):
            "The companion manifest is invalid: \(reason)"
        case .unsafeFilePath(let path):
            "The companion advertised an unsafe file path: \(path)"
        case let .changedDuringSync(itemID):
            "Workshop item \(itemID) changed while it was being copied. Please sync again."
        case let .fileSizeMismatch(path, expected, actual):
            "Downloaded \(path) was \(actual) bytes; the manifest expected \(expected) bytes."
        case .filesystemFailure(let reason):
            "Could not update the local Workshop library: \(reason)"
        case .transportFailure(let reason):
            "Could not communicate with the companion: \(reason)"
        }
    }
}

/// Downloads immutable protocol-v1 companion snapshots into the local Workshop cache.
///
/// Every changed item is assembled under `.staging`, verified against a freshly fetched
/// manifest, and then exchanged into place with a same-volume atomic rename. Items no
/// longer present in the Windows manifest are deliberately retained locally.
public actor CompanionSyncClient {
    public typealias ProgressHandler = @Sendable (CompanionSyncProgress) -> Void

    public static let supportedProtocolVersion = 1
    public static let wallpaperEngineAppID = "431960"
    public static let markerFileName = ".keira-sync.json"

    public nonisolated static var defaultDestinationRoot: URL {
        KeiraFileSystemPaths.current.workshopRoot
    }

    public nonisolated static func makeEphemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60
        return URLSession(configuration: configuration)
    }

    private let baseURL: URL
    private let token: String
    private let destinationRoot: URL
    private let session: URLSession
    private let redirectDelegate = RejectRedirectDelegate()
    private let fileManager = FileManager.default

    public init(
        baseURL: URL,
        token: String,
        destinationRoot: URL? = nil,
        session: URLSession? = nil
    ) throws {
        self.baseURL = try Self.validatedBaseURL(baseURL)
        do {
            self.token = try CompanionTokenStore.validatedToken(token)
        } catch {
            throw CompanionSyncError.invalidToken
        }
        self.destinationRoot = (destinationRoot ?? Self.defaultDestinationRoot).standardizedFileURL
        self.session = session ?? Self.makeEphemeralSession()
    }

    public func fetchManifest() async throws -> CompanionManifest {
        let manifestURL = baseURL.appendingPathComponent("v1/manifest", isDirectory: false)
        let (data, response) = try await data(for: request(url: manifestURL))
        guard data.count <= 16 * 1_024 * 1_024 else {
            throw CompanionSyncError.invalidManifest("response exceeds the 16 MiB safety limit")
        }

        let manifest: CompanionManifest
        do {
            manifest = try JSONDecoder().decode(CompanionManifest.self, from: data)
        } catch {
            throw CompanionSyncError.invalidManifest("could not decode JSON: \(error.localizedDescription)")
        }
        try validate(manifest)
        guard response.url.map({ Self.sameOrigin($0, baseURL) }) ?? false else {
            throw CompanionSyncError.invalidResponse
        }
        return manifest
    }

    @discardableResult
    public func sync(progress: ProgressHandler? = nil) async throws -> CompanionSyncReport {
        progress?(CompanionSyncProgress(phase: .fetchingManifest))
        let initialManifest = try await fetchManifest()
        let root = try prepareDestinationRoot()

        var unchangedItems: [CompanionManifestItem] = []
        var changedItems: [CompanionManifestItem] = []
        for item in initialManifest.items {
            let destination = root.appendingPathComponent(item.id, isDirectory: true)
            if existingItem(item, at: destination) {
                unchangedItems.append(item)
            } else {
                changedItems.append(item)
            }
        }

        guard !changedItems.isEmpty else {
            progress?(CompanionSyncProgress(phase: .complete))
            return CompanionSyncReport(
                manifest: initialManifest,
                installedItemIDs: [],
                unchangedItemIDs: unchangedItems.map(\.id)
            )
        }

        let totalBytes = try sumBytes(changedItems.map(\.sizeBytes), context: "sync size")
        let stagingContainer = root.appendingPathComponent(".staging", isDirectory: true)
        try ensurePrivateDirectory(stagingContainer)
        let stagingRoot = stagingContainer
            .appendingPathComponent("sync-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(
                at: stagingRoot,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw CompanionSyncError.filesystemFailure(error.localizedDescription)
        }
        defer { try? fileManager.removeItem(at: stagingRoot) }

        var completedBytes: Int64 = 0
        for item in changedItems {
            try Task.checkCancellation()
            let itemStagingURL = stagingRoot.appendingPathComponent(item.id, isDirectory: true)
            do {
                try fileManager.createDirectory(
                    at: itemStagingURL,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw CompanionSyncError.filesystemFailure(error.localizedDescription)
            }

            for file in item.files {
                try Task.checkCancellation()
                progress?(CompanionSyncProgress(
                    phase: .downloading,
                    itemID: item.id,
                    completedBytes: completedBytes,
                    totalBytes: totalBytes
                ))
                try await download(file, for: item, to: itemStagingURL)
                let (newTotal, overflow) = completedBytes.addingReportingOverflow(file.sizeBytes)
                guard !overflow else {
                    throw CompanionSyncError.invalidManifest("download size overflow")
                }
                completedBytes = newTotal
            }

            try verifyStagedItem(item, at: itemStagingURL)
            try writeMarker(for: item, to: itemStagingURL)
        }

        progress?(CompanionSyncProgress(
            phase: .verifyingManifest,
            completedBytes: completedBytes,
            totalBytes: totalBytes
        ))
        let finalManifest = try await fetchManifest()
        let finalItemsByID = Dictionary(uniqueKeysWithValues: finalManifest.items.map { ($0.id, $0) })
        for item in changedItems {
            guard finalItemsByID[item.id] == item else {
                throw CompanionSyncError.changedDuringSync(itemID: item.id)
            }
        }

        var installedItemIDs: [String] = []
        for item in changedItems {
            try Task.checkCancellation()
            progress?(CompanionSyncProgress(
                phase: .installing,
                itemID: item.id,
                completedBytes: completedBytes,
                totalBytes: totalBytes
            ))
            let stagedItem = stagingRoot.appendingPathComponent(item.id, isDirectory: true)
            let destination = root.appendingPathComponent(item.id, isDirectory: true)
            try atomicInstall(stagedItem: stagedItem, destination: destination)
            installedItemIDs.append(item.id)
        }

        progress?(CompanionSyncProgress(
            phase: .complete,
            completedBytes: completedBytes,
            totalBytes: totalBytes
        ))
        return CompanionSyncReport(
            manifest: finalManifest,
            installedItemIDs: installedItemIDs,
            unchangedItemIDs: unchangedItems.map(\.id)
        )
    }

    private func validate(_ manifest: CompanionManifest) throws {
        guard manifest.protocolVersion == Self.supportedProtocolVersion else {
            throw CompanionSyncError.invalidManifest(
                "unsupported protocol version \(manifest.protocolVersion)"
            )
        }
        guard manifest.appId == Self.wallpaperEngineAppID else {
            throw CompanionSyncError.invalidManifest("unexpected Steam App ID \(manifest.appId)")
        }
        guard manifest.items.count <= 100_000 else {
            throw CompanionSyncError.invalidManifest("item count exceeds the safety limit")
        }

        var itemIDs = Set<String>()
        for item in manifest.items {
            guard isDecimalIdentifier(item.id), itemIDs.insert(item.id).inserted else {
                throw CompanionSyncError.invalidManifest("invalid or duplicate item ID \(item.id)")
            }
            guard isDecimalIdentifier(item.manifestId) else {
                throw CompanionSyncError.invalidManifest(
                    "item \(item.id) has an invalid manifest ID"
                )
            }
            guard item.fileCount >= 0,
                  item.fileCount == item.files.count,
                  item.sizeBytes >= 0 else {
                throw CompanionSyncError.invalidManifest(
                    "item \(item.id) has inconsistent file totals"
                )
            }

            var canonicalPaths = Set<String>()
            var fileSizes: [Int64] = []
            for file in item.files {
                guard file.sizeBytes >= 0, file.modifiedAtMs >= 0 else {
                    throw CompanionSyncError.invalidManifest(
                        "item \(item.id) has a negative file size or timestamp"
                    )
                }
                let components = try safePathComponents(file.path)
                let canonical = components
                    .joined(separator: "/")
                    .precomposedStringWithCanonicalMapping
                    .lowercased(with: Locale(identifier: "en_US_POSIX"))
                guard canonicalPaths.insert(canonical).inserted else {
                    throw CompanionSyncError.invalidManifest(
                        "item \(item.id) has duplicate file path \(file.path)"
                    )
                }
                _ = try validatedDownloadURL(file, itemID: item.id, components: components)
                fileSizes.append(file.sizeBytes)
            }

            let advertisedSize = try sumBytes(fileSizes, context: "item \(item.id)")
            guard advertisedSize == item.sizeBytes else {
                throw CompanionSyncError.invalidManifest(
                    "item \(item.id) file sizes do not add up to sizeBytes"
                )
            }
        }
    }

    private func download(
        _ file: CompanionManifestFile,
        for item: CompanionManifestItem,
        to itemStagingURL: URL
    ) async throws {
        let components = try safePathComponents(file.path)
        let downloadURL = try validatedDownloadURL(file, itemID: item.id, components: components)
        let outputURL = try outputURL(for: components, under: itemStagingURL)
        do {
            try fileManager.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw CompanionSyncError.filesystemFailure(error.localizedDescription)
        }

        let (temporaryURL, response) = try await downloadedFile(for: request(url: downloadURL))
        guard response.url.map({ Self.sameOrigin($0, baseURL) }) ?? false else {
            throw CompanionSyncError.invalidResponse
        }

        let actualSize: Int64
        do {
            let values = try temporaryURL.resourceValues(forKeys: [
                .fileSizeKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw CompanionSyncError.filesystemFailure("download is not a regular file")
            }
            actualSize = Int64(values.fileSize ?? -1)
        } catch let error as CompanionSyncError {
            throw error
        } catch {
            throw CompanionSyncError.filesystemFailure(error.localizedDescription)
        }
        guard actualSize == file.sizeBytes else {
            throw CompanionSyncError.fileSizeMismatch(
                path: file.path,
                expected: file.sizeBytes,
                actual: actualSize
            )
        }

        do {
            try fileManager.moveItem(at: temporaryURL, to: outputURL)
            try fileManager.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: Double(file.modifiedAtMs) / 1_000)],
                ofItemAtPath: outputURL.path
            )
        } catch {
            throw CompanionSyncError.filesystemFailure(error.localizedDescription)
        }
    }

    private func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
            guard let response = response as? HTTPURLResponse else {
                throw CompanionSyncError.invalidResponse
            }
            guard response.statusCode == 200 else {
                throw CompanionSyncError.httpStatus(response.statusCode)
            }
            return (data, response)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CompanionSyncError {
            throw error
        } catch {
            throw CompanionSyncError.transportFailure(error.localizedDescription)
        }
    }

    private func downloadedFile(for request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        do {
            let (url, response) = try await session.download(for: request, delegate: redirectDelegate)
            guard let response = response as? HTTPURLResponse else {
                throw CompanionSyncError.invalidResponse
            }
            guard response.statusCode == 200 else {
                throw CompanionSyncError.httpStatus(response.statusCode)
            }
            return (url, response)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CompanionSyncError {
            throw error
        } catch {
            throw CompanionSyncError.transportFailure(error.localizedDescription)
        }
    }

    private func request(url: URL) -> URLRequest {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 60
        )
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func safePathComponents(_ path: String) throws -> [String] {
        guard !path.isEmpty,
              path.utf8.count <= 16_384,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              !path.contains("\0"),
              !path.contains(":") else {
            throw CompanionSyncError.unsafeFilePath(path)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              path != Self.markerFileName else {
            throw CompanionSyncError.unsafeFilePath(path)
        }
        return components
    }

    private func validatedDownloadURL(
        _ file: CompanionManifestFile,
        itemID: String,
        components: [String]
    ) throws -> URL {
        guard file.downloadPath.utf8.count <= 32_768,
              file.downloadPath.hasPrefix("/"),
              let urlComponents = URLComponents(string: file.downloadPath),
              urlComponents.scheme == nil,
              urlComponents.host == nil,
              urlComponents.user == nil,
              urlComponents.password == nil,
              urlComponents.port == nil,
              urlComponents.query == nil,
              urlComponents.fragment == nil,
              urlComponents.percentEncodedPath == file.downloadPath else {
            throw CompanionSyncError.invalidManifest(
                "item \(itemID) contains an off-origin download path"
            )
        }

        let encodedSegments = file.downloadPath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard encodedSegments.count == components.count + 5,
              encodedSegments[0].isEmpty,
              encodedSegments[1] == "v1",
              encodedSegments[2] == "items",
              encodedSegments[3] == itemID,
              encodedSegments[4] == "files" else {
            throw CompanionSyncError.invalidManifest(
                "item \(itemID) contains an unexpected download endpoint"
            )
        }

        for (encoded, expected) in zip(encodedSegments.dropFirst(5), components) {
            guard let decoded = encoded.removingPercentEncoding, decoded == expected else {
                throw CompanionSyncError.invalidManifest(
                    "item \(itemID) download path does not match \(file.path)"
                )
            }
        }

        guard let absoluteURL = URL(string: file.downloadPath, relativeTo: baseURL)?.absoluteURL,
              Self.sameOrigin(absoluteURL, baseURL) else {
            throw CompanionSyncError.invalidManifest(
                "item \(itemID) contains an off-origin download URL"
            )
        }
        return absoluteURL
    }

    private func outputURL(for components: [String], under root: URL) throws -> URL {
        var candidate = root
        for component in components {
            candidate.appendPathComponent(component, isDirectory: false)
        }
        candidate = candidate.standardizedFileURL
        guard isContained(candidate, in: root) else {
            throw CompanionSyncError.unsafeFilePath(components.joined(separator: "/"))
        }
        return candidate
    }

    private func existingItem(_ item: CompanionManifestItem, at destination: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }

        let markerURL = markerURLForRead(in: destination)
        guard let data = try? Data(contentsOf: markerURL),
              let marker = try? JSONDecoder().decode(SyncMarker.self, from: data),
              marker.protocolVersion == Self.supportedProtocolVersion,
              marker.appId == Self.wallpaperEngineAppID,
              marker.itemId == item.id,
              marker.manifestId == item.manifestId,
              marker.fileCount == item.fileCount,
              marker.sizeBytes == item.sizeBytes else {
            return false
        }

        for file in item.files {
            guard let components = try? safePathComponents(file.path),
                  let url = try? outputURL(for: components, under: destination),
                  isContained(url.resolvingSymlinksInPath(), in: destination),
                  let values = try? url.resourceValues(forKeys: [
                    .fileSizeKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                  ]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  Int64(values.fileSize ?? -1) == file.sizeBytes else {
                return false
            }
        }
        return true
    }

    private func markerURLForRead(in itemDirectory: URL) -> URL {
        itemDirectory.appendingPathComponent(
            Self.markerFileName,
            isDirectory: false
        )
    }

    private func verifyStagedItem(_ item: CompanionManifestItem, at root: URL) throws {
        var actualBytes: Int64 = 0
        var actualFileCount = 0
        for file in item.files {
            let components = try safePathComponents(file.path)
            let url = try outputURL(for: components, under: root)
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [
                    .fileSizeKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ])
            } catch {
                throw CompanionSyncError.filesystemFailure(error.localizedDescription)
            }
            guard values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let fileSize = values.fileSize else {
                throw CompanionSyncError.filesystemFailure("\(file.path) is not a regular file")
            }
            let size = Int64(fileSize)
            guard size == file.sizeBytes else {
                throw CompanionSyncError.fileSizeMismatch(
                    path: file.path,
                    expected: file.sizeBytes,
                    actual: size
                )
            }
            let (newTotal, overflow) = actualBytes.addingReportingOverflow(size)
            guard !overflow else {
                throw CompanionSyncError.invalidManifest("staged item size overflow")
            }
            actualBytes = newTotal
            actualFileCount += 1
        }
        guard actualFileCount == item.fileCount, actualBytes == item.sizeBytes else {
            throw CompanionSyncError.invalidManifest(
                "staged item \(item.id) does not match its advertised totals"
            )
        }
    }

    private func writeMarker(for item: CompanionManifestItem, to root: URL) throws {
        let marker = SyncMarker(
            protocolVersion: Self.supportedProtocolVersion,
            appId: Self.wallpaperEngineAppID,
            itemId: item.id,
            manifestId: item.manifestId,
            fileCount: item.fileCount,
            sizeBytes: item.sizeBytes,
            installedAt: ISO8601DateFormatter().string(from: Date())
        )
        do {
            let data = try JSONEncoder.keiraMarkerEncoder.encode(marker)
            try data.write(
                to: root.appendingPathComponent(Self.markerFileName, isDirectory: false),
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
        } catch {
            throw CompanionSyncError.filesystemFailure(error.localizedDescription)
        }
    }

    private func prepareDestinationRoot() throws -> URL {
        do {
            try fileManager.createDirectory(
                at: destinationRoot,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let root = destinationRoot.resolvingSymlinksInPath().standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw CompanionSyncError.filesystemFailure("destination is not a directory")
            }
            return root
        } catch let error as CompanionSyncError {
            throw error
        } catch {
            throw CompanionSyncError.filesystemFailure(error.localizedDescription)
        }
    }

    private func ensurePrivateDirectory(_ url: URL) throws {
        do {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard isDirectory.boolValue,
                      values.isDirectory == true,
                      values.isSymbolicLink != true else {
                    throw CompanionSyncError.filesystemFailure(
                        "\(url.lastPathComponent) is not a safe directory"
                    )
                }
            } else {
                try fileManager.createDirectory(
                    at: url,
                    withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700]
                )
            }
        } catch let error as CompanionSyncError {
            throw error
        } catch {
            throw CompanionSyncError.filesystemFailure(error.localizedDescription)
        }
    }

    private func atomicInstall(stagedItem: URL, destination: URL) throws {
        do {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else {
                    throw CompanionSyncError.filesystemFailure(
                        "existing item \(destination.lastPathComponent) is not a directory"
                    )
                }
                let result = stagedItem.path.withCString { stagedPath in
                    destination.path.withCString { destinationPath in
                        renamex_np(stagedPath, destinationPath, UInt32(RENAME_SWAP))
                    }
                }
                guard result == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                // The old item now occupies stagedItem. It is removed by the sync-root cleanup.
            } else {
                try fileManager.moveItem(at: stagedItem, to: destination)
            }
        } catch let error as CompanionSyncError {
            throw error
        } catch {
            throw CompanionSyncError.filesystemFailure(error.localizedDescription)
        }
    }

    private func sumBytes(_ sizes: [Int64], context: String) throws -> Int64 {
        var total: Int64 = 0
        for size in sizes {
            guard size >= 0 else {
                throw CompanionSyncError.invalidManifest("\(context) contains a negative size")
            }
            let (newTotal, overflow) = total.addingReportingOverflow(size)
            guard !overflow else {
                throw CompanionSyncError.invalidManifest("\(context) overflows Int64")
            }
            total = newTotal
        }
        return total
    }

    private func isContained(_ candidate: URL, in root: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    private func isDecimalIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) }
    }

    private nonisolated static func validatedBaseURL(_ url: URL) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawScheme = components.scheme,
              let rawHost = components.host,
              !rawHost.isEmpty else {
            throw CompanionSyncError.invalidEndpoint("enter a complete HTTP or HTTPS URL")
        }
        let scheme = rawScheme.lowercased()
        guard scheme == "https" || scheme == "http" else {
            throw CompanionSyncError.invalidEndpoint("only HTTP and HTTPS are supported")
        }
        guard components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else {
            throw CompanionSyncError.invalidEndpoint(
                "credentials, paths, queries, and fragments are not allowed"
            )
        }
        if let port = components.port, !(1 ... 65_535).contains(port) {
            throw CompanionSyncError.invalidEndpoint("the port is outside the valid range")
        }
        guard scheme == "https" || isPrivateLANHost(rawHost) else {
            throw CompanionSyncError.invalidEndpoint(
                "unencrypted HTTP is limited to localhost and private-LAN addresses"
            )
        }

        components.scheme = scheme
        components.percentEncodedPath = ""
        guard let normalized = components.url else {
            throw CompanionSyncError.invalidEndpoint("the URL could not be normalized")
        }
        return normalized
    }

    private nonisolated static func sameOrigin(_ candidate: URL, _ base: URL) -> Bool {
        guard let candidateComponents = URLComponents(
            url: candidate,
            resolvingAgainstBaseURL: false
        ), let baseComponents = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return false
        }
        let candidateScheme = candidateComponents.scheme?.lowercased()
        let baseScheme = baseComponents.scheme?.lowercased()
        let candidateHost = normalizedHost(candidateComponents.host)
        let baseHost = normalizedHost(baseComponents.host)
        return candidateScheme == baseScheme
            && candidateHost == baseHost
            && effectivePort(candidateComponents) == effectivePort(baseComponents)
    }

    private nonisolated static func effectivePort(_ components: URLComponents) -> Int? {
        if let port = components.port { return port }
        return switch components.scheme?.lowercased() {
        case "http": 80
        case "https": 443
        default: nil
        }
    }

    private nonisolated static func normalizedHost(_ host: String?) -> String? {
        guard var host = host?.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".")) else {
            return nil
        }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        return host
    }

    private nonisolated static func isPrivateLANHost(_ host: String) -> Bool {
        let host = normalizedHost(host) ?? ""
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }

        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        let ipv4Bytes = octets.compactMap { UInt8($0) }
        if octets.count == 4, ipv4Bytes.count == 4 {
            let bytes = ipv4Bytes
            return bytes[0] == 10
                || bytes[0] == 127
                || (bytes[0] == 172 && (16 ... 31).contains(bytes[1]))
                || (bytes[0] == 192 && bytes[1] == 168)
                || (bytes[0] == 169 && bytes[1] == 254)
                || (bytes[0] == 100 && (64 ... 127).contains(bytes[1]))
        }

        var address = in6_addr()
        let parsed = host.withCString { inet_pton(AF_INET6, $0, &address) }
        guard parsed == 1 else { return false }
        let bytes = withUnsafeBytes(of: &address) { Array($0) }
        if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes.last == 1 {
            return true
        }
        if bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) {
            return true
        }
        if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            let mapped = Array(bytes[12 ... 15])
            return mapped[0] == 10
                || mapped[0] == 127
                || (mapped[0] == 172 && (16 ... 31).contains(mapped[1]))
                || (mapped[0] == 192 && mapped[1] == 168)
                || (mapped[0] == 169 && mapped[1] == 254)
                || (mapped[0] == 100 && (64 ... 127).contains(mapped[1]))
        }
        return false
    }
}

private struct SyncMarker: Codable, Sendable {
    let protocolVersion: Int
    let appId: String
    let itemId: String
    let manifestId: String
    let fileCount: Int
    let sizeBytes: Int64
    let installedAt: String
}

private final class RejectRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private extension JSONEncoder {
    static var keiraMarkerEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
