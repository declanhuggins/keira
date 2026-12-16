import Darwin
import CryptoKit
import Foundation

public enum CompanionClientError: Error, Equatable, LocalizedError, Sendable {
    case invalidEndpoint(String)
    case invalidToken
    case invalidResponse
    case httpStatus(Int)
    case requestEndpointUnavailable
    case acquisitionTimedOut(String)
    case preparationFailed(String)
    case itemUnavailable(String)
    case unsafeManifest(String)
    case unsafePath(String)
    case sourceChanged(String)
    case insufficientStorage
    case fileSizeMismatch(String)
    case fileDigestMismatch(String)
    case filesystem(String)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let reason): "The Keira host address is not allowed: \(reason)"
        case .invalidToken: "The pairing token must be 20–256 visible ASCII characters."
        case .invalidResponse: "The Keira host returned an unreadable response."
        case .httpStatus(401): "The desktop rejected the saved pairing credential. Forget this desktop and scan its current Keira pairing code."
        case .httpStatus(let status): "The Keira host returned HTTP \(status)."
        case .requestEndpointUnavailable: "This Keira host cannot queue Workshop IDs yet."
        case .acquisitionTimedOut(let id): "The desktop is still waiting for Steam to finish item \(id). You can leave it queued and try again later."
        case .preparationFailed(let message): message
        case .itemUnavailable(let id): "Workshop item \(id) has not finished downloading on the host."
        case .unsafeManifest(let reason): "The Keira host manifest is unsafe: \(reason)"
        case .unsafePath(let path): "The Keira host advertised an unsafe file path: \(path)"
        case .sourceChanged(let id): "Workshop item \(id) changed while it was transferring. Try again."
        case .insufficientStorage: "This iPhone does not have enough available storage for that wallpaper."
        case .fileSizeMismatch(let path): "The downloaded file size did not match the host manifest: \(path)"
        case .fileDigestMismatch(let path): "The downloaded file checksum did not match the host manifest: \(path)"
        case .filesystem(let reason): "Keira could not update its library: \(reason)"
        case .transport(let reason): "Keira could not reach the paired host: \(reason)"
        }
    }
}

public actor CompanionClient {
    public typealias ProgressHandler = @MainActor @Sendable (CompanionSyncProgress) -> Void

    public static let protocolVersion = 1
    public static let wallpaperEngineAppID = "431960"
    private static let stagingSessionName = ".session-\(UUID().uuidString.lowercased())"
    private static let maximumStagingEntries = 512
    private static let unknownStagingRetention: TimeInterval = 7 * 24 * 60 * 60
    private static let maximumPreviewBytes = 12 * 1_024 * 1_024

    private let baseURL: URL
    private let token: String
    private let destinationRoot: URL
    private let policy: CompanionTransferPolicy
    private let session: URLSession
    private let fileManager = FileManager.default

    public init(
        baseURL: URL,
        token: String,
        destinationRoot: URL,
        policy: CompanionTransferPolicy = CompanionTransferPolicy(),
        session: URLSession? = nil
    ) throws {
        self.baseURL = try Self.validate(baseURL: baseURL)
        guard (try? CredentialStore.validatePairingToken(token)) == token else {
            throw CompanionClientError.invalidToken
        }
        self.token = token
        self.destinationRoot = destinationRoot.standardizedFileURL
        self.policy = policy
        self.session = session ?? Self.makeSession()
    }

    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.waitsForConnectivity = true
        return URLSession(configuration: configuration)
    }

    public func fetchManifest() async throws -> CompanionManifest {
        let url = baseURL.appendingPathComponent("v1/manifest", isDirectory: false)
        let (data, response) = try await responseData(
            for: request(url: url),
            maximumBytes: policy.maximumManifestBytes
        )
        let manifest: CompanionManifest
        do {
            manifest = try JSONDecoder().decode(CompanionManifest.self, from: data)
        } catch {
            throw CompanionClientError.unsafeManifest("JSON could not be decoded")
        }
        guard response.url.map({ Self.sameOrigin($0, baseURL) }) == true else {
            throw CompanionClientError.invalidResponse
        }
        try validate(manifest)
        return manifest
    }

    public func requestAcquisition(_ identifier: WorkshopIdentifier) async throws -> CompanionAcquisition {
        let url = baseURL.appendingPathComponent("v1/requests", isDirectory: false)
        var request = request(url: url)
        request.httpMethod = "POST"
        request.setValue("respond-async", forHTTPHeaderField: "Prefer")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(AcquisitionRequest(itemId: identifier.rawValue))

        let data: Data
        do {
            (data, _) = try await responseData(
                for: request,
                validStatus: 200 ... 202,
                maximumBytes: 64 * 1_024
            )
        } catch CompanionClientError.httpStatus(404) {
            return CompanionAcquisition(
                itemID: identifier,
                state: .unsupported,
                workshopURL: identifier.workshopURL
            )
        }
        let payload: AcquisitionResponse
        do { payload = try JSONDecoder().decode(AcquisitionResponse.self, from: data) }
        catch { throw CompanionClientError.invalidResponse }
        guard payload.protocolVersion == Self.protocolVersion,
              payload.appId == Self.wallpaperEngineAppID,
              payload.request.itemId == identifier.rawValue,
              payload.request.workshopURL == identifier.workshopURL.absoluteString else {
            throw CompanionClientError.invalidResponse
        }
        let state = try payload.request.validatedState()
        return CompanionAcquisition(
            itemID: identifier,
            state: state,
            workshopURL: identifier.workshopURL,
            message: payload.request.message
        )
    }

    public func acquisitionStatus(_ identifier: WorkshopIdentifier) async throws -> CompanionAcquisition {
        let url = baseURL.appendingPathComponent("v1/requests", isDirectory: false)
        let (data, _) = try await responseData(
            for: request(url: url),
            maximumBytes: 256 * 1_024
        )
        let payload: AcquisitionListResponse
        do { payload = try JSONDecoder().decode(AcquisitionListResponse.self, from: data) }
        catch { throw CompanionClientError.invalidResponse }
        guard payload.protocolVersion == Self.protocolVersion,
              payload.appId == Self.wallpaperEngineAppID,
              payload.requestCount == payload.requests.count,
              let record = payload.requests.first(where: { $0.itemId == identifier.rawValue }),
              record.workshopURL == identifier.workshopURL.absoluteString else {
            throw CompanionClientError.invalidResponse
        }
        return CompanionAcquisition(
            itemID: identifier,
            state: try record.validatedState(),
            workshopURL: identifier.workshopURL,
            message: record.message
        )
    }

    /// Downloads only the authenticated, manifest-verified artwork selected by
    /// the desktop rendition. Library browsing never pulls a full video or
    /// Scene package just to paint a tile.
    public func previewData(for item: CompanionManifestItem) async throws -> Data {
        guard let preview = item.preview,
              let file = item.files.first(where: { $0.path == preview }),
              file.sizeBytes > 0,
              file.sizeBytes <= Int64(Self.maximumPreviewBytes) else {
            throw CompanionClientError.itemUnavailable(item.id)
        }
        let components = try safeComponents(file.path)
        let url = try downloadURL(for: file, itemID: item.id, components: components)
        let (data, response) = try await responseData(
            for: request(url: url),
            maximumBytes: Self.maximumPreviewBytes
        )
        guard response.url.map({ Self.sameOrigin($0, baseURL) }) == true,
              Int64(data.count) == file.sizeBytes else {
            throw CompanionClientError.fileSizeMismatch(file.path)
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == file.sha256 else {
            throw CompanionClientError.fileDigestMismatch(file.path)
        }
        return data
    }

    /// Requests a fresh, uncropped representative frame from the paired Mac.
    /// Unlike the installed rendition, this retains the complete desktop
    /// canvas so the crop editor can pan beyond the original phone framing.
    public func cropPreviewData(for identifier: WorkshopIdentifier) async throws -> Data {
        let url = baseURL.appendingPathComponent("v1/renditions/preview", isDirectory: false)
        var request = request(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("image/jpeg", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(AcquisitionRequest(itemId: identifier.rawValue))
        let (data, response) = try await responseData(
            for: request,
            maximumBytes: Self.maximumPreviewBytes
        )
        let mediaType = response.value(forHTTPHeaderField: "Content-Type")?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard mediaType == "image/jpeg", !data.isEmpty else {
            throw CompanionClientError.invalidResponse
        }
        return data
    }

    @discardableResult
    public func sync(
        itemID: WorkshopIdentifier,
        progress: ProgressHandler? = nil
    ) async throws -> WallpaperProject {
        await progress?(CompanionSyncProgress(
            phase: .fetchingManifest,
            itemID: itemID.rawValue,
            completedBytes: 0,
            totalBytes: 0
        ))
        let initialManifest = try await fetchManifest()
        guard let item = initialManifest.items.first(where: { $0.id == itemID.rawValue }) else {
            throw CompanionClientError.itemUnavailable(itemID.rawValue)
        }
        let root = try prepareDestinationRoot()
        try preflightStorage(for: item, at: root)
        let stagingContainer = try prepareStagingSession(under: root)
        let stagingRoot = stagingContainer.appendingPathComponent(
            "\(item.id)-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try fileManager.createDirectory(
                at: stagingRoot,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw CompanionClientError.filesystem(error.localizedDescription)
        }
        defer { try? fileManager.removeItem(at: stagingRoot) }

        var completedBytes: Int64 = 0
        for file in item.files {
            try Task.checkCancellation()
            await progress?(CompanionSyncProgress(
                phase: .downloading,
                itemID: item.id,
                completedBytes: completedBytes,
                totalBytes: item.sizeBytes
            ))
            try await download(
                file,
                item: item,
                completedBefore: completedBytes,
                totalBytes: item.sizeBytes,
                progress: progress,
                to: stagingRoot
            )
            completedBytes += file.sizeBytes
        }

        await progress?(CompanionSyncProgress(
            phase: .verifying,
            itemID: item.id,
            completedBytes: completedBytes,
            totalBytes: item.sizeBytes
        ))
        let finalManifest = try await fetchManifest()
        guard finalManifest.items.first(where: { $0.id == item.id }) == item else {
            throw CompanionClientError.sourceChanged(item.id)
        }
        _ = try ProjectParser().parse(directoryURL: stagingRoot)
        try writeMarker(item: item, under: stagingRoot)

        await progress?(CompanionSyncProgress(
            phase: .installing,
            itemID: item.id,
            completedBytes: completedBytes,
            totalBytes: item.sizeBytes
        ))
        let destination = root.appendingPathComponent(item.id, isDirectory: true)
        try atomicInstall(staged: stagingRoot, destination: destination)
        await progress?(CompanionSyncProgress(
            phase: .complete,
            itemID: item.id,
            completedBytes: completedBytes,
            totalBytes: item.sizeBytes
        ))
        return try ProjectParser().parse(directoryURL: destination)
    }

    private func validate(_ manifest: CompanionManifest) throws {
        guard manifest.protocolVersion == Self.protocolVersion else {
            throw CompanionClientError.unsafeManifest("unsupported protocol version")
        }
        guard manifest.appId == Self.wallpaperEngineAppID else {
            throw CompanionClientError.unsafeManifest("unexpected Steam App ID")
        }
        guard manifest.items.count <= 100_000 else {
            throw CompanionClientError.unsafeManifest("too many items")
        }
        var itemIDs = Set<String>()
        for item in manifest.items {
            guard Self.isCanonicalUInt64(item.id, allowsZero: false),
                  Self.isCanonicalUInt64(item.manifestId, allowsZero: false),
                  Self.isCanonicalUInt64(item.timeUpdated, allowsZero: true),
                  itemIDs.insert(item.id).inserted,
                  item.fileCount == item.files.count,
                  item.fileCount >= 0,
                  item.fileCount <= policy.maximumFileCount,
                  item.sizeBytes >= 0,
                  item.sizeBytes <= policy.maximumItemBytes,
                  item.title?.utf8.count ?? 0 <= ProjectParser.maximumTitleBytes,
                  item.description?.utf8.count ?? 0 <= ProjectParser.maximumSummaryBytes,
                  item.type?.utf8.count ?? 0 <= 32,
                  item.mobileType?.utf8.count ?? 0 <= 32,
                  item.entrypoint?.utf8.count ?? 0 <= 16_384,
                  item.preview?.utf8.count ?? 0 <= 16_384,
                  item.contentRating?.utf8.count ?? 0 <= 32 else {
                throw CompanionClientError.unsafeManifest("invalid item \(item.id)")
            }
            var total: Int64 = 0
            var canonicalPaths = Set<String>()
            for file in item.files {
                guard file.sizeBytes >= 0, file.sizeBytes <= policy.maximumFileBytes,
                      Self.isSHA256(file.sha256),
                      file.modifiedAtMs >= 0 else {
                    throw CompanionClientError.unsafeManifest("invalid file metadata")
                }
                let components = try safeComponents(file.path)
                let canonical = components.joined(separator: "/")
                    .precomposedStringWithCanonicalMapping
                    .lowercased(with: Locale(identifier: "en_US_POSIX"))
                guard canonicalPaths.insert(canonical).inserted else {
                    throw CompanionClientError.unsafeManifest("duplicate file path")
                }
                _ = try downloadURL(for: file, itemID: item.id, components: components)
                let (sum, overflow) = total.addingReportingOverflow(file.sizeBytes)
                guard !overflow else { throw CompanionClientError.unsafeManifest("size overflow") }
                total = sum
            }
            guard total == item.sizeBytes else {
                throw CompanionClientError.unsafeManifest("item byte total does not match")
            }
        }
    }

    private func download(
        _ file: CompanionManifestFile,
        item: CompanionManifestItem,
        completedBefore: Int64,
        totalBytes: Int64,
        progress: ProgressHandler?,
        to root: URL
    ) async throws {
        let components = try safeComponents(file.path)
        let remoteURL = try downloadURL(for: file, itemID: item.id, components: components)
        let localURL = try containedURL(components: components, under: root)
        do {
            try fileManager.createDirectory(
                at: localURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw CompanionClientError.filesystem(error.localizedDescription)
        }

        let downloadDelegate = CompanionDownloadDelegate(
            maximumBytes: file.sizeBytes,
            onProgress: { totalBytesWritten in
                guard let progress else { return }
                Task { @MainActor in
                    progress(CompanionSyncProgress(
                        phase: .downloading,
                        itemID: item.id,
                        completedBytes: min(
                            totalBytes,
                            completedBefore + totalBytesWritten
                        ),
                        totalBytes: totalBytes
                    ))
                }
            }
        )
        do {
            var transferRequest = request(url: remoteURL)
            transferRequest.setValue("import", forHTTPHeaderField: "X-KEIRA-Transfer")
            let (temporaryURL, rawResponse) = try await session.download(
                for: transferRequest,
                delegate: downloadDelegate
            )
            guard let response = rawResponse as? HTTPURLResponse,
                  response.statusCode == 200,
                  response.url.map({ Self.sameOrigin($0, baseURL) }) == true else {
                throw CompanionClientError.invalidResponse
            }
            let values = try temporaryURL.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  Int64(values.fileSize ?? -1) == file.sizeBytes else {
                throw CompanionClientError.fileSizeMismatch(file.path)
            }
            let digest = try await Self.sha256(at: temporaryURL)
            guard digest == file.sha256 else {
                throw CompanionClientError.fileDigestMismatch(file.path)
            }
            try fileManager.moveItem(at: temporaryURL, to: localURL)
            try fileManager.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: Double(file.modifiedAtMs) / 1_000)],
                ofItemAtPath: localURL.path
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CompanionClientError {
            throw error
        } catch {
            if (error as? URLError)?.code == .cancelled,
               downloadDelegate.didExceedLimit {
                throw CompanionClientError.fileSizeMismatch(file.path)
            }
            throw CompanionClientError.transport(error.localizedDescription)
        }
    }

    private func responseData(
        for request: URLRequest,
        validStatus: ClosedRange<Int> = 200 ... 200,
        maximumBytes: Int
    ) async throws -> (Data, HTTPURLResponse) {
        let downloadDelegate = CompanionDownloadDelegate(
            maximumBytes: Int64(maximumBytes)
        )
        do {
            // AsyncBytes yields one UInt8 at a time. That is useful for truly
            // streaming parsers, but manifests are decoded only after the full
            // response arrives and the per-byte async iteration becomes very
            // expensive for large desktop libraries. Keep the same live byte
            // bound while letting URLSession stream the body to a temporary
            // file in native-sized chunks.
            let (temporaryURL, rawResponse) = try await session.download(
                for: request,
                delegate: downloadDelegate
            )
            guard let response = rawResponse as? HTTPURLResponse else {
                throw CompanionClientError.invalidResponse
            }
            guard validStatus.contains(response.statusCode) else {
                throw CompanionClientError.httpStatus(response.statusCode)
            }
            guard response.url.map({ Self.sameOrigin($0, baseURL) }) == true,
                  response.expectedContentLength <= Int64(maximumBytes) else {
                throw CompanionClientError.invalidResponse
            }
            let values = try temporaryURL.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            guard values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let fileSize = values.fileSize,
                  fileSize >= 0,
                  fileSize <= maximumBytes else {
                throw CompanionClientError.invalidResponse
            }
            let data = try Data(contentsOf: temporaryURL)
            guard data.count == fileSize else { throw CompanionClientError.invalidResponse }
            return (data, response)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CompanionClientError {
            throw error
        } catch {
            if (error as? URLError)?.code == .cancelled,
               downloadDelegate.didExceedLimit {
                throw CompanionClientError.invalidResponse
            }
            throw CompanionClientError.transport(error.localizedDescription)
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

    private func safeComponents(_ path: String) throws -> [String] {
        guard !path.isEmpty, path.utf8.count <= 16_384,
              !path.hasPrefix("/"), !path.contains("\\"),
              !path.contains("\0"), !path.contains(":") else {
            throw CompanionClientError.unsafePath(path)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              path != ".keira-ios-sync.json" else {
            throw CompanionClientError.unsafePath(path)
        }
        return components
    }

    private func downloadURL(
        for file: CompanionManifestFile,
        itemID: String,
        components: [String]
    ) throws -> URL {
        guard file.downloadPath.hasPrefix("/"), file.downloadPath.utf8.count <= 32_768,
              let parsed = URLComponents(string: file.downloadPath),
              parsed.scheme == nil, parsed.host == nil, parsed.user == nil,
              parsed.password == nil, parsed.query == nil, parsed.fragment == nil,
              parsed.percentEncodedPath == file.downloadPath else {
            throw CompanionClientError.unsafeManifest("off-origin download path")
        }
        let segments = file.downloadPath.split(
            separator: "/",
            omittingEmptySubsequences: false
        ).map(String.init)
        guard segments.count == components.count + 5,
              segments[0].isEmpty, segments[1] == "v1", segments[2] == "items",
              segments[3] == itemID, segments[4] == "files" else {
            throw CompanionClientError.unsafeManifest("unexpected download endpoint")
        }
        for (encoded, expected) in zip(segments.dropFirst(5), components) {
            guard encoded.removingPercentEncoding == expected else {
                throw CompanionClientError.unsafeManifest("download path mismatch")
            }
        }
        guard let url = URL(string: file.downloadPath, relativeTo: baseURL)?.absoluteURL,
              Self.sameOrigin(url, baseURL) else {
            throw CompanionClientError.unsafeManifest("off-origin download URL")
        }
        return url
    }

    private func containedURL(components: [String], under root: URL) throws -> URL {
        var candidate = root
        for component in components { candidate.appendPathComponent(component) }
        candidate = candidate.standardizedFileURL
        guard isContained(candidate, in: root) else {
            throw CompanionClientError.unsafePath(components.joined(separator: "/"))
        }
        return candidate
    }

    private func preflightStorage(for item: CompanionManifestItem, at root: URL) throws {
        guard item.sizeBytes <= policy.maximumItemBytes else {
            throw CompanionClientError.unsafeManifest("item exceeds the transfer limit")
        }
        let values = try? root.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        let available = values?.volumeAvailableCapacityForImportantUsage
            ?? values?.volumeAvailableCapacity.map(Int64.init)
        if let available, available < item.sizeBytes + 256 * 1_024 * 1_024 {
            throw CompanionClientError.insufficientStorage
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
            let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw CompanionClientError.filesystem("library root is not a safe directory")
            }
            var excludedRoot = root
            var backupValues = URLResourceValues()
            backupValues.isExcludedFromBackup = true
            try excludedRoot.setResourceValues(backupValues)
            return root
        } catch let error as CompanionClientError {
            throw error
        } catch {
            throw CompanionClientError.filesystem(error.localizedDescription)
        }
    }

    private func ensurePrivateDirectory(_ url: URL) throws {
        do {
            if !fileManager.fileExists(atPath: url.path) {
                do {
                    try fileManager.createDirectory(
                        at: url,
                        withIntermediateDirectories: false,
                        attributes: [.posixPermissions: 0o700]
                    )
                } catch {
                    guard fileManager.fileExists(atPath: url.path) else { throw error }
                }
            }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw CompanionClientError.filesystem("staging root is unsafe")
            }
        } catch let error as CompanionClientError {
            throw error
        } catch {
            throw CompanionClientError.filesystem(error.localizedDescription)
        }
    }

    private func prepareStagingSession(under root: URL) throws -> URL {
        let stagingRoot = root.appendingPathComponent(".staging", isDirectory: true)
        try ensurePrivateDirectory(stagingRoot)
        do {
            let children = try fileManager.contentsOfDirectory(
                at: stagingRoot,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .creationDateKey,
                    .contentModificationDateKey,
                ],
                options: []
            )
            guard children.count <= Self.maximumStagingEntries else {
                throw CompanionClientError.filesystem("staging root contains too many entries")
            }
            let now = Date()
            for child in children {
                guard child.deletingLastPathComponent().standardizedFileURL == stagingRoot.standardizedFileURL,
                      child.lastPathComponent != Self.stagingSessionName else {
                    continue
                }
                let values: URLResourceValues
                do {
                    values = try child.resourceValues(forKeys: [
                        .isDirectoryKey,
                        .isSymbolicLinkKey,
                        .creationDateKey,
                        .contentModificationDateKey,
                    ])
                } catch {
                    guard fileManager.fileExists(atPath: child.path) else { continue }
                    throw error
                }
                let age = now.timeIntervalSince(
                    values.contentModificationDate ?? values.creationDate ?? .distantPast
                )
                let belongsToPriorSession = Self.isStagingSessionName(child.lastPathComponent)
                let isOldInternalEntry = age >= Self.unknownStagingRetention
                guard belongsToPriorSession || isOldInternalEntry else { continue }
                guard values.isDirectory == true || values.isSymbolicLink == true else {
                    if isOldInternalEntry { try removeStaleStagingEntry(child) }
                    continue
                }
                try removeStaleStagingEntry(child)
            }

            let sessionRoot = stagingRoot.appendingPathComponent(
                Self.stagingSessionName,
                isDirectory: true
            )
            guard isContained(sessionRoot, in: stagingRoot) else {
                throw CompanionClientError.filesystem("staging session escaped its root")
            }
            try ensurePrivateDirectory(sessionRoot)
            return sessionRoot
        } catch let error as CompanionClientError {
            throw error
        } catch {
            throw CompanionClientError.filesystem(error.localizedDescription)
        }
    }

    private nonisolated static func isStagingSessionName(_ name: String) -> Bool {
        guard name.hasPrefix(".session-") else { return false }
        return UUID(uuidString: String(name.dropFirst(".session-".count))) != nil
    }

    private func removeStaleStagingEntry(_ url: URL) throws {
        do {
            try fileManager.removeItem(at: url)
        } catch {
            guard fileManager.fileExists(atPath: url.path) else { return }
            throw error
        }
    }

    private func writeMarker(item: CompanionManifestItem, under root: URL) throws {
        let marker = SyncMarker(
            protocolVersion: Self.protocolVersion,
            appId: Self.wallpaperEngineAppID,
            itemId: item.id,
            manifestId: item.manifestId,
            installedAt: ISO8601DateFormatter().string(from: Date())
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(marker).write(
                to: root.appendingPathComponent(".keira-ios-sync.json"),
                options: [.atomic, .completeFileProtectionUnlessOpen]
            )
        } catch {
            throw CompanionClientError.filesystem(error.localizedDescription)
        }
    }

    private func atomicInstall(staged: URL, destination: URL) throws {
        do {
            if fileManager.fileExists(atPath: destination.path) {
                let values = try destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    throw CompanionClientError.filesystem("existing item is unsafe")
                }
                let result = staged.path.withCString { stagedPath in
                    destination.path.withCString { destinationPath in
                        renamex_np(stagedPath, destinationPath, UInt32(RENAME_SWAP))
                    }
                }
                guard result == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                try fileManager.moveItem(at: staged, to: destination)
            }
        } catch let error as CompanionClientError {
            throw error
        } catch {
            throw CompanionClientError.filesystem(error.localizedDescription)
        }
    }

    private func isContained(_ candidate: URL, in root: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    public nonisolated static func validate(baseURL: URL) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let schemeValue = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              schemeValue == "http" || schemeValue == "https" else {
            throw CompanionClientError.invalidEndpoint("enter a complete HTTP or HTTPS URL")
        }
        guard components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else {
            throw CompanionClientError.invalidEndpoint("credentials, paths, queries, and fragments are not allowed")
        }
        guard schemeValue == "https" || isPrivateHost(host) else {
            throw CompanionClientError.invalidEndpoint("plain HTTP is limited to private networks")
        }
        components.scheme = schemeValue
        components.percentEncodedPath = ""
        guard let url = components.url else {
            throw CompanionClientError.invalidEndpoint("the address could not be normalized")
        }
        return url
    }

    private nonisolated static func isPrivateHost(_ source: String) -> Bool {
        let normalized = normalizedHost(source)
        // URLComponents preserves an IPv6 scope identifier (for example
        // `fe80::1%en0`). The scope is required to connect but is not part of
        // the address bytes used to classify link-local/private traffic.
        let host = normalized.split(separator: "%", maxSplits: 1).first.map(String.init)
            ?? normalized
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") {
            return true
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { UInt8($0) }
        if parts.count == 4, bytes.count == 4 {
            return bytes[0] == 10 || bytes[0] == 127
                || (bytes[0] == 172 && (16 ... 31).contains(bytes[1]))
                || (bytes[0] == 192 && bytes[1] == 168)
                || (bytes[0] == 169 && bytes[1] == 254)
                // Tailscale assigns IPv4 addresses from 100.64.0.0/10. The
                // overlay encrypts traffic before it leaves the device.
                || (bytes[0] == 100 && (64 ... 127).contains(bytes[1]))
        }
        var address = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &address) }) == 1 else { return false }
        let raw = withUnsafeBytes(of: &address) { Array($0) }
        return (raw.dropLast().allSatisfy { $0 == 0 } && raw.last == 1)
            || raw[0] & 0xFE == 0xFC
            || (raw[0] == 0xFE && raw[1] & 0xC0 == 0x80)
    }

    private nonisolated static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = URLComponents(url: lhs, resolvingAgainstBaseURL: false),
              let right = URLComponents(url: rhs, resolvingAgainstBaseURL: false) else { return false }
        return left.scheme?.lowercased() == right.scheme?.lowercased()
            && normalizedHost(left.host ?? "") == normalizedHost(right.host ?? "")
            && effectivePort(left) == effectivePort(right)
    }

    private nonisolated static func normalizedHost(_ source: String) -> String {
        var host = source.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        return host
    }

    private nonisolated static func effectivePort(_ components: URLComponents) -> Int? {
        components.port ?? (components.scheme?.lowercased() == "https" ? 443 : 80)
    }

    private nonisolated static func isCanonicalUInt64(
        _ value: String,
        allowsZero: Bool
    ) -> Bool {
        guard let parsed = UInt64(value), String(parsed) == value else { return false }
        return allowsZero || parsed > 0
    }

    private nonisolated static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48 ... 57).contains($0) || (97 ... 102).contains($0)
        }
    }

    private nonisolated static func sha256(at url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                try Task.checkCancellation()
                guard let data = try handle.read(upToCount: 1_024 * 1_024), !data.isEmpty else {
                    break
                }
                hasher.update(data: data)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }
}

private struct AcquisitionRequest: Encodable {
    let itemId: String
}

private struct AcquisitionResponse: Decodable {
    let protocolVersion: Int
    let appId: String
    let created: Bool
    let request: AcquisitionRecord
}

private struct AcquisitionRecord: Decodable {
    let itemId: String
    let available: Bool
    let workshopURL: String
    let state: String?
    let message: String?

    func validatedState() throws -> CompanionAcquisitionState {
        guard message.map({ $0.utf8.count <= 2_048 }) ?? true else {
            throw CompanionClientError.invalidResponse
        }
        guard let state else { return available ? .available : .queued }
        guard let parsed = CompanionAcquisitionState(rawValue: state),
              parsed != .unsupported,
              available == (parsed == .available) else {
            throw CompanionClientError.invalidResponse
        }
        return parsed
    }
}

private struct AcquisitionListResponse: Decodable {
    let protocolVersion: Int
    let appId: String
    let requestCount: Int
    let requests: [AcquisitionRecord]
}

private struct SyncMarker: Codable {
    let protocolVersion: Int
    let appId: String
    let itemId: String
    let manifestId: String
    let installedAt: String
}

private final class CompanionDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let maximumBytes: Int64
    private let onProgress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var exceededLimit = false

    init(
        maximumBytes: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void = { _ in }
    ) {
        self.maximumBytes = maximumBytes
        self.onProgress = onProgress
    }

    var didExceedLimit: Bool {
        lock.withLock { exceededLimit }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten)
        guard totalBytesWritten > maximumBytes else { return }
        lock.withLock { exceededLimit = true }
        downloadTask.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {}
}
