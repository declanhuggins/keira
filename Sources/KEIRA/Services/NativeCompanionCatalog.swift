import CryptoKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum NativeCompanionCatalogError: Error, LocalizedError, Sendable {
    case unsafeItem(String)
    case fileChanged
    case filesystem(String)
    case manifestTooLarge

    var errorDescription: String? {
        switch self {
        case .unsafeItem(let reason): reason
        case .fileChanged: "A wallpaper changed while Keira was preparing it for transfer."
        case .filesystem(let reason): reason
        case .manifestTooLarge: "The mobile catalog exceeded its 15 MiB safety limit."
        }
    }
}

struct NativeCompanionFileFingerprint: Codable, Equatable, Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
    let size: Int64
    let modificationSeconds: Int64
    let modificationNanoseconds: Int64
    let changeSeconds: Int64
    let changeNanoseconds: Int64

    init(stat value: stat) {
        device = UInt64(value.st_dev)
        inode = UInt64(value.st_ino)
        size = Int64(value.st_size)
        modificationSeconds = Int64(value.st_mtimespec.tv_sec)
        modificationNanoseconds = Int64(value.st_mtimespec.tv_nsec)
        changeSeconds = Int64(value.st_ctimespec.tv_sec)
        changeNanoseconds = Int64(value.st_ctimespec.tv_nsec)
    }
}

struct NativeCompanionFileSnapshot: Sendable {
    let itemID: String
    let relativePath: String
    let components: [String]
    let rootURL: URL
    let rootFingerprint: NativeCompanionFileFingerprint
    let fingerprint: NativeCompanionFileFingerprint
    let sizeBytes: Int64
    let modifiedAtMilliseconds: Int64
    let sha256: String
    let downloadPath: String
    let inlineData: Data?
    let transferCompletedBeforeBytes: Int64
    let transferTotalBytes: Int64

    func reportingTransferProgress(
        completedBeforeBytes: Int64,
        totalBytes: Int64
    ) -> NativeCompanionFileSnapshot {
        NativeCompanionFileSnapshot(
            itemID: itemID,
            relativePath: relativePath,
            components: components,
            rootURL: rootURL,
            rootFingerprint: rootFingerprint,
            fingerprint: fingerprint,
            sizeBytes: sizeBytes,
            modifiedAtMilliseconds: modifiedAtMilliseconds,
            sha256: sha256,
            downloadPath: downloadPath,
            inlineData: inlineData,
            transferCompletedBeforeBytes: completedBeforeBytes,
            transferTotalBytes: totalBytes
        )
    }
}

struct NativeCompanionCatalogSnapshot: Sendable {
    let generatedAt: String
    let manifestData: Data
    let itemFilesByDownloadPath: [String: NativeCompanionFileSnapshot]
    let availableItemIDs: Set<String>
}

enum NativeCompanionPreparationPhase: Equatable, Sendable {
    case rendering
}

/// Reuses content digests while the filesystem identity of a file is stable.
/// Workshop libraries commonly contain hundreds of gigabytes; hashing every
/// byte for every phone refresh makes an otherwise healthy host look offline.
final class NativeCompanionDigestCache: @unchecked Sendable {
    private struct Record: Codable {
        let fingerprint: NativeCompanionFileFingerprint
        let digest: String
    }

    private let lock = NSLock()
    private var values: [NativeCompanionFileFingerprint: String] = [:]
    private let maximumEntries: Int
    private let storageURL: URL?
    private var isDirty = false

    init(
        maximumEntries: Int = 250_000,
        storageURL: URL? = NativeCompanionDigestCache.defaultStorageURL
    ) {
        self.maximumEntries = max(1, maximumEntries)
        self.storageURL = storageURL
        values = Self.load(storageURL: storageURL, maximumEntries: self.maximumEntries)
    }

    func value(for fingerprint: NativeCompanionFileFingerprint) -> String? {
        lock.withLock { values[fingerprint] }
    }

    func insert(_ digest: String, for fingerprint: NativeCompanionFileFingerprint) {
        lock.withLock {
            if values.count >= maximumEntries, values[fingerprint] == nil {
                // A reset is bounded and safe; subsequent reads repopulate it.
                values.removeAll(keepingCapacity: true)
            }
            values[fingerprint] = digest
            isDirty = true
        }
    }

    func persist() {
        guard let storageURL else { return }
        let records: [Record]? = lock.withLock {
            guard isDirty else { return nil }
            isDirty = false
            return values.map { Record(fingerprint: $0.key, digest: $0.value) }
        }
        guard let records,
              let data = try? JSONEncoder().encode(records),
              data.count <= 32 * 1_024 * 1_024 else { return }
        do {
            let directory = storageURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try data.write(to: storageURL, options: .atomic)
            _ = chmod(storageURL.path, S_IRUSR | S_IWUSR)
        } catch {
            // A cache failure may make a refresh slower, never less correct.
        }
    }

    private static var defaultStorageURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.keiraengine.keira", isDirectory: true)
            .appendingPathComponent("companion-digests-v1.json", isDirectory: false)
    }

    private static func load(
        storageURL: URL?,
        maximumEntries: Int
    ) -> [NativeCompanionFileFingerprint: String] {
        guard let storageURL,
              let values = try? storageURL.resourceValues(forKeys: [
                  .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
              ]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize,
              size > 0,
              size <= 32 * 1_024 * 1_024,
              let data = try? Data(contentsOf: storageURL),
              let records = try? JSONDecoder().decode([Record].self, from: data),
              records.count <= maximumEntries else { return [:] }
        var result: [NativeCompanionFileFingerprint: String] = [:]
        for record in records where record.digest.count == 64
            && record.digest.allSatisfy({ $0.isHexDigit }) {
            result[record.fingerprint] = record.digest.lowercased()
        }
        return result
    }
}

actor NativeCompanionCatalog {
    typealias ProjectProvider = @MainActor @Sendable () async -> [WallpaperProject]
    typealias MobileRenditionProvider = @MainActor @Sendable (WallpaperProject) async throws
        -> NativeCompanionMobileRendition
    typealias MobilePreviewProvider = @MainActor @Sendable (WallpaperProject) async throws -> Data
    typealias SnapshotBuilder = @Sendable ([WallpaperProject], [String: BuiltItem]) throws
        -> NativeCompanionCatalogSnapshot
    typealias ItemBuilder = @Sendable (WallpaperProject) throws -> BuiltItem

    private let projectProvider: ProjectProvider
    private let snapshotBuilder: SnapshotBuilder
    private let itemBuilder: ItemBuilder
    private let mobileRenditionProvider: MobileRenditionProvider?
    private let mobilePreviewProvider: MobilePreviewProvider?
    private let snapshotTTL: TimeInterval
    private let now: @Sendable () -> Date
    private var latestSnapshot: NativeCompanionCatalogSnapshot?
    private var latestSnapshotDate: Date?
    private var inFlightRefresh: Task<NativeCompanionCatalogSnapshot, Error>?
    private var preparedItems: [String: BuiltItem] = [:]
    private var catalogRevision: UInt64 = 0

    init(
        projectProvider: @escaping ProjectProvider,
        snapshotTTL: TimeInterval = 30,
        now: @escaping @Sendable () -> Date = Date.init,
        snapshotBuilder: SnapshotBuilder? = nil,
        itemBuilder: ItemBuilder? = nil,
        mobileRenditionProvider: MobileRenditionProvider? = nil,
        mobilePreviewProvider: MobilePreviewProvider? = nil
    ) {
        self.projectProvider = projectProvider
        self.snapshotTTL = max(0, snapshotTTL)
        self.now = now
        self.mobileRenditionProvider = mobileRenditionProvider
        self.mobilePreviewProvider = mobilePreviewProvider
        if let snapshotBuilder {
            self.snapshotBuilder = snapshotBuilder
        } else {
            let builder = NativeCompanionCatalogBuilder()
            self.snapshotBuilder = { try builder.buildIndex(projects: $0, preparedItems: $1) }
        }
        if let itemBuilder {
            self.itemBuilder = itemBuilder
        } else {
            let builder = NativeCompanionCatalogBuilder()
            self.itemBuilder = { try builder.buildPreparedItem($0) }
        }
    }

    func refresh() async throws -> NativeCompanionCatalogSnapshot {
        if let latestSnapshot, let latestSnapshotDate,
           now().timeIntervalSince(latestSnapshotDate) < snapshotTTL {
            return latestSnapshot
        }
        if let inFlightRefresh { return try await inFlightRefresh.value }

        let projects = await projectProvider()
        // `projectProvider` crosses to MainActor, so another request may have
        // populated the cache or started work while this actor was reentrant.
        if let latestSnapshot, let latestSnapshotDate,
           now().timeIntervalSince(latestSnapshotDate) < snapshotTTL {
            return latestSnapshot
        }
        if let inFlightRefresh { return try await inFlightRefresh.value }

        let snapshotBuilder = self.snapshotBuilder
        let preparedItems = self.preparedItems
        let refreshRevision = catalogRevision
        let refresh = Task.detached(priority: .utility) {
            try snapshotBuilder(projects, preparedItems)
        }
        inFlightRefresh = refresh
        defer { inFlightRefresh = nil }
        let snapshot = try await refresh.value
        if refreshRevision == catalogRevision {
            latestSnapshot = snapshot
            latestSnapshotDate = now()
        }
        return snapshot
    }

    func current() async throws -> NativeCompanionCatalogSnapshot {
        if let latestSnapshot { return latestSnapshot }
        return try await refresh()
    }

    /// Returns the last completely verified catalog without making an iPhone
    /// wait while hundreds of desktop projects are re-processed. Stale data is
    /// safe here because every file request is reopened and identity-checked;
    /// a refresh runs concurrently and replaces the snapshot atomically.
    func servingSnapshot() async throws -> NativeCompanionCatalogSnapshot {
        guard let latestSnapshot else { return try await refresh() }
        if let latestSnapshotDate,
           now().timeIntervalSince(latestSnapshotDate) >= snapshotTTL,
           inFlightRefresh == nil {
            Task { [weak self] in
                _ = try? await self?.refresh()
            }
        }
        return latestSnapshot
    }

    /// Builds the transfer rendition for exactly one user-requested project,
    /// then atomically publishes it into the otherwise metadata-only catalog.
    func prepare(
        itemID: String,
        progress: (@Sendable (NativeCompanionPreparationPhase) async -> Void)? = nil
    ) async throws -> NativeCompanionCatalogSnapshot {
        let projects = await projectProvider()
        guard let project = projects.first(where: { $0.workshopID == itemID }) else {
            return try await servingSnapshot()
        }
        await progress?(.rendering)
        let item: BuiltItem
        if let mobileRenditionProvider {
            let rendition = try await mobileRenditionProvider(project)
            let builder = NativeCompanionCatalogBuilder()
            item = try await Task.detached(priority: .userInitiated) {
                try builder.buildPreparedItem(project, mobileRendition: rendition)
            }.value
        } else {
            let itemBuilder = self.itemBuilder
            item = try await Task.detached(priority: .userInitiated) {
                try itemBuilder(project)
            }.value
        }
        catalogRevision &+= 1
        preparedItems[itemID] = item
        let snapshotBuilder = self.snapshotBuilder
        let preparedItems = self.preparedItems
        let snapshot = try await Task.detached(priority: .utility) {
            try snapshotBuilder(projects, preparedItems)
        }.value
        latestSnapshot = snapshot
        latestSnapshotDate = now()
        return snapshot
    }

    /// Renders an uncropped representative frame only while the phone's crop
    /// editor is open. It is deliberately kept out of the transfer catalog so
    /// the normal iPhone import remains small.
    func mobilePreview(itemID: String) async throws -> Data? {
        guard let mobilePreviewProvider else { return nil }
        let projects = await projectProvider()
        guard let project = projects.first(where: { $0.workshopID == itemID }) else {
            return nil
        }
        let data = try await mobilePreviewProvider(project)
        guard !data.isEmpty, data.count <= 12 * 1_024 * 1_024 else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The full-scene mobile preview exceeds Keira's safe transfer limit."
            )
        }
        return data
    }
}

struct NativeCompanionMobileRendition: Sendable {
    let mediaURL: URL
    let kind: WallpaperKind
}

struct NativeCompanionCatalogBuilder: Sendable {
    static let maximumManifestBytes = 15 * 1_024 * 1_024
    static let maximumFileCount = 100_000
    static let maximumEntryCount = 200_000
    static let maximumDirectoryDepth = 64
    static let maximumFileBytes: Int64 = 8 * 1_024 * 1_024 * 1_024
    static let maximumItemBytes: Int64 = 12 * 1_024 * 1_024 * 1_024
    static let maximumPathBytes = 16 * 1_024
    static let maximumDownloadPathBytes = 32 * 1_024
    static let maximumSegmentBytes = 255
    static let maximumWarnings = 10_000
    static let maximumCandidateItems = 10_000
    static let maximumCatalogPreviewBytes: Int64 = 12 * 1_024 * 1_024
    static let maximumCatalogPreviewPixels: Int64 = 64_000_000
    static let mobilePixelWidth = 1_206
    static let mobilePixelHeight = 2_622

    private static let manifestEnvelopeReserveBytes = 64 * 1_024
    private static let maximumPortraitSourceBytes: Int64 = 64 * 1_024 * 1_024

    private static let ignoredTransferMarkers = Set([
        CompanionSyncClient.markerFileName,
        ".keira-ios-sync.json",
    ])

    private let entryLimit: Int
    private let digestCache: NativeCompanionDigestCache

    init(
        maximumEntryCount: Int = NativeCompanionCatalogBuilder.maximumEntryCount,
        digestCache: NativeCompanionDigestCache = NativeCompanionDigestCache()
    ) {
        entryLimit = max(1, min(maximumEntryCount, Self.maximumEntryCount))
        self.digestCache = digestCache
    }

    func build(projects: [WallpaperProject]) throws -> NativeCompanionCatalogSnapshot {
        try buildCatalog(projects: projects, preparedItems: nil)
    }

    func buildIndex(
        projects: [WallpaperProject],
        preparedItems: [String: BuiltItem]
    ) throws -> NativeCompanionCatalogSnapshot {
        try buildCatalog(projects: projects, preparedItems: preparedItems)
    }

    func buildPreparedItem(_ project: WallpaperProject) throws -> BuiltItem {
        let item = try buildItem(project)
        digestCache.persist()
        return item
    }

    func buildPreparedItem(
        _ project: WallpaperProject,
        mobileRendition: NativeCompanionMobileRendition
    ) throws -> BuiltItem {
        let item = try buildItem(project, mobileRendition: mobileRendition)
        digestCache.persist()
        return item
    }

    private func buildCatalog(
        projects: [WallpaperProject],
        preparedItems: [String: BuiltItem]?
    ) throws -> NativeCompanionCatalogSnapshot {
        var projectsByWorkshopID: [String: WallpaperProject] = [:]
        var omittedItems = false
        for project in projects {
            guard let workshopID = project.workshopID,
                  Self.isCanonicalUInt64(workshopID),
                  project.kind != .application else { continue }
            if projectsByWorkshopID[workshopID] == nil,
               projectsByWorkshopID.count >= Self.maximumCandidateItems {
                omittedItems = true
                continue
            }
            projectsByWorkshopID[workshopID] = projectsByWorkshopID[workshopID] ?? project
        }

        // Charge each fragment once against a conservative payload budget.
        // This keeps construction linear even for a very large library.
        let payloadBudget = Self.maximumManifestBytes - Self.manifestEnvelopeReserveBytes
        var payloadBytes = 0
        var acceptedItems: [BuiltItem] = []
        var warnings: [NativeManifestWarning] = []
        var omittedWarnings = false
        for project in projectsByWorkshopID.values.sorted(by: Self.compareProjectIDs) {
            do {
                let item: BuiltItem
                if let preparedItems {
                    item = preparedItems[project.workshopID ?? ""] ?? placeholderItem(project)
                } else {
                    item = try buildItem(project)
                }
                let encodedBytes = try Self.encodedFragmentSize(item.manifest) + 1
                if payloadBytes + encodedBytes <= payloadBudget {
                    payloadBytes += encodedBytes
                    acceptedItems.append(item)
                } else {
                    omittedItems = true
                }
            } catch {
                let warning = NativeManifestWarning(
                    code: "ITEM_REJECTED",
                    itemId: project.workshopID,
                    message: boundedUTF8(
                        error.localizedDescription,
                        maximumBytes: 1_024
                    ) ?? "The installed item was rejected safely."
                )
                let encodedBytes = try Self.encodedFragmentSize(warning) + 1
                if warnings.count < Self.maximumWarnings,
                   payloadBytes + encodedBytes <= payloadBudget {
                    payloadBytes += encodedBytes
                    warnings.append(warning)
                } else {
                    omittedWarnings = true
                }
            }
        }

        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let generatedAt = dateFormatter.string(from: Date())
        let manifest = NativeManifest(
            protocolVersion: CompanionPairingContract.protocolVersion,
            appId: CompanionPairingContract.wallpaperEngineAppID,
            generatedAt: generatedAt,
            items: acceptedItems.map(\.manifest),
            warnings: finalWarnings(
                warnings,
                omittedItems: omittedItems,
                omittedWarnings: omittedWarnings
            )
        )
        let data = try Self.encodedManifest(manifest)
        guard data.count <= Self.maximumManifestBytes else {
            throw NativeCompanionCatalogError.manifestTooLarge
        }
        var files: [String: NativeCompanionFileSnapshot] = [:]
        for item in acceptedItems {
            for file in item.files {
                files[file.downloadPath] = file
            }
        }
        digestCache.persist()
        return NativeCompanionCatalogSnapshot(
            generatedAt: generatedAt,
            manifestData: data,
            itemFilesByDownloadPath: files,
            availableItemIDs: Set(acceptedItems.compactMap {
                $0.manifest.mobileOptimized && !$0.files.isEmpty ? $0.manifest.id : nil
            })
        )
    }

    private func placeholderItem(_ project: WallpaperProject) -> BuiltItem {
        let itemID = project.workshopID ?? "1"
        let mobileKind: WallpaperKind = switch project.kind {
        case .image, .video: project.kind
        case .scene, .web: .image
        case .application, .unknown: .unknown
        }
        var previewSnapshot: NativeCompanionFileSnapshot?
        var previewCandidates = [project.previewURL].compactMap { $0 }
        if project.kind == .image,
           let entryURL = project.entryURL,
           !previewCandidates.contains(entryURL) {
            previewCandidates.append(entryURL)
        }
        for previewURL in previewCandidates {
            guard let candidate = try? externalSnapshot(
                at: previewURL,
                itemID: itemID,
                targetName: Self.mobilePreviewName(for: previewURL.lastPathComponent)
            ), candidate.sizeBytes <= Self.maximumCatalogPreviewBytes,
            Self.isDecodableCatalogPreview(candidate) else { continue }
            previewSnapshot = candidate
            break
        }
        let previewFiles = previewSnapshot.map { [$0] } ?? []
        let manifestFiles = previewFiles.map {
            NativeManifestFile(
                path: $0.relativePath,
                sizeBytes: $0.sizeBytes,
                modifiedAtMs: $0.modifiedAtMilliseconds,
                sha256: $0.sha256,
                downloadPath: $0.downloadPath
            )
        }
        let previewBytes = previewFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let previewName = previewSnapshot?.relativePath
        let manifestID = previewFiles.isEmpty
            ? itemID
            : Self.snapshotIdentifier(previewFiles)
        let updated = previewSnapshot.map { String(max(0, $0.modifiedAtMilliseconds / 1_000)) } ?? "0"
        return BuiltItem(
            manifest: NativeManifestItem(
                id: itemID,
                title: boundedUTF8(project.title, maximumBytes: 512),
                description: boundedUTF8(project.description, maximumBytes: 4 * 1_024),
                type: project.kind.rawValue,
                contentRating: boundedUTF8(
                    project.contentRating.title.lowercased(),
                    maximumBytes: 32
                ) ?? "mature",
                entrypoint: nil,
                preview: previewName,
                mobileType: mobileKind.rawValue,
                mobileOptimized: false,
                manifestId: manifestID,
                timeUpdated: updated,
                fileCount: manifestFiles.count,
                sizeBytes: previewBytes,
                files: manifestFiles
            ),
            files: previewFiles
        )
    }

    private func buildItem(
        _ project: WallpaperProject,
        mobileRendition: NativeCompanionMobileRendition? = nil
    ) throws -> BuiltItem {
        guard let itemID = project.workshopID else {
            throw NativeCompanionCatalogError.unsafeItem("The project has no Workshop ID.")
        }
        let rootURL = project.directoryURL.standardizedFileURL
        let rootHandle = try NativeCompanionFileAccess.openRoot(rootURL)
        defer { Darwin.close(rootHandle.descriptor) }

        var files: [NativeCompanionFileSnapshot] = []
        var collisionKeys = Set<String>()
        var totalEntries = 0
        var totalBytes: Int64 = 0

        func scanDirectory(
            descriptor: Int32,
            components parentComponents: [String],
            depth: Int
        ) throws {
            try NativeCompanionFileAccess.forEachDirectoryEntry(descriptor: descriptor) { segment in
                totalEntries += 1
                guard totalEntries <= entryLimit else {
                    throw NativeCompanionCatalogError.unsafeItem(
                        "The wallpaper contains too many filesystem entries."
                    )
                }
                try validate(segment: segment)
                let components = parentComponents + [segment]
                let relativePath = components.joined(separator: "/")
                guard relativePath.utf8.count <= Self.maximumPathBytes else {
                    throw NativeCompanionCatalogError.unsafeItem(
                        "The wallpaper contains an overlong path."
                    )
                }
                let collisionKey = relativePath
                    .precomposedStringWithCanonicalMapping
                    .lowercased(with: Locale(identifier: "en_US_POSIX"))
                guard collisionKeys.insert(collisionKey).inserted else {
                    throw NativeCompanionCatalogError.unsafeItem(
                        "The wallpaper contains a case-insensitive path collision."
                    )
                }

                let entry = try NativeCompanionFileAccess.inspectEntry(
                    parentDescriptor: descriptor,
                    name: segment
                )
                switch entry.kind {
                case .symbolicLink:
                    throw NativeCompanionCatalogError.unsafeItem(
                        "The wallpaper contains a symbolic link."
                    )
                case .directory:
                    guard depth < Self.maximumDirectoryDepth else {
                        throw NativeCompanionCatalogError.unsafeItem(
                            "The wallpaper directory tree is too deep."
                        )
                    }
                    let opened = try NativeCompanionFileAccess.openDirectoryEntry(
                        parentDescriptor: descriptor,
                        name: segment,
                        expected: entry.fingerprint
                    )
                    defer { Darwin.close(opened.descriptor) }
                    try scanDirectory(
                        descriptor: opened.descriptor,
                        components: components,
                        depth: depth + 1
                    )
                    guard try NativeCompanionFileAccess.fingerprint(
                        descriptor: opened.descriptor,
                        expectedKind: .directory
                    ) == opened.fingerprint else {
                        throw NativeCompanionCatalogError.fileChanged
                    }
                    return
                case .other:
                    throw NativeCompanionCatalogError.unsafeItem(
                        "The wallpaper contains a non-regular file."
                    )
                case .regularFile:
                    break
                }

                if components.count == 1,
                   Self.ignoredTransferMarkers.contains(components[0]) {
                    return
                }
                guard files.count < Self.maximumFileCount else {
                    throw NativeCompanionCatalogError.unsafeItem(
                        "The wallpaper contains too many files."
                    )
                }

                let downloadPath = try Self.downloadPath(itemID: itemID, components: components)
                let opened = try NativeCompanionFileAccess.openRegularFileEntry(
                    parentDescriptor: descriptor,
                    name: segment,
                    expected: entry.fingerprint
                )
                defer { Darwin.close(opened.descriptor) }
                guard opened.fingerprint.size >= 0,
                      opened.fingerprint.size <= Self.maximumFileBytes else {
                    throw NativeCompanionCatalogError.unsafeItem(
                        "The wallpaper contains a file larger than 8 GiB."
                    )
                }
                let digest: String
                if let cached = digestCache.value(for: opened.fingerprint) {
                    guard try NativeCompanionFileAccess.fingerprint(
                        descriptor: opened.descriptor,
                        expectedKind: .regularFile
                    ) == opened.fingerprint else {
                        throw NativeCompanionCatalogError.fileChanged
                    }
                    digest = cached
                } else {
                    digest = try Self.sha256(
                        descriptor: opened.descriptor,
                        expected: opened.fingerprint
                    )
                    digestCache.insert(digest, for: opened.fingerprint)
                }
                let modifiedAtMilliseconds = try Self.modifiedAtMilliseconds(
                    opened.fingerprint
                )
                let (newTotal, overflow) = totalBytes.addingReportingOverflow(
                    opened.fingerprint.size
                )
                guard !overflow, newTotal <= Self.maximumItemBytes else {
                    throw NativeCompanionCatalogError.unsafeItem(
                        "The wallpaper exceeds the 12 GiB transfer limit."
                    )
                }
                totalBytes = newTotal
                files.append(NativeCompanionFileSnapshot(
                    itemID: itemID,
                    relativePath: relativePath,
                    components: components,
                    rootURL: rootURL,
                    rootFingerprint: rootHandle.fingerprint,
                    fingerprint: opened.fingerprint,
                    sizeBytes: opened.fingerprint.size,
                    modifiedAtMilliseconds: modifiedAtMilliseconds,
                    sha256: digest,
                    downloadPath: downloadPath,
                    inlineData: nil,
                    transferCompletedBeforeBytes: 0,
                    transferTotalBytes: opened.fingerprint.size
                ))
            }
        }

        try scanDirectory(descriptor: rootHandle.descriptor, components: [], depth: 0)
        guard try NativeCompanionFileAccess.fingerprint(
            descriptor: rootHandle.descriptor,
            expectedKind: .directory
        ) == rootHandle.fingerprint else {
            throw NativeCompanionCatalogError.fileChanged
        }

        files.sort { $0.relativePath < $1.relativePath }
        guard files.contains(where: { $0.relativePath == "project.json" }) else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The wallpaper does not contain a regular project.json."
            )
        }
        let availablePaths = Set(files.map(\.relativePath))
        guard let originalManifest = files.first(where: { $0.relativePath == "project.json" }) else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The wallpaper does not contain a regular project.json."
            )
        }

        let originalEntry = Self.relativePath(
            project.entryURL,
            root: rootURL,
            availablePaths: availablePaths
        )
        let originalPreview = Self.relativePath(
            project.previewURL,
            root: rootURL,
            availablePaths: availablePaths
        )
        let mobileMedia: NativeCompanionFileSnapshot
        let mobileKind: WallpaperKind
        if let mobileRendition {
            guard mobileRendition.kind == .image || mobileRendition.kind == .video else {
                throw NativeCompanionCatalogError.unsafeItem(
                    "The desktop renderer returned an unsupported mobile rendition."
                )
            }
            mobileKind = mobileRendition.kind
            mobileMedia = try externalSnapshot(
                at: mobileRendition.mediaURL,
                itemID: itemID,
                targetName: mobileRendition.kind == .video ? "wallpaper.mov" : "wallpaper.jpg"
            )
        } else { switch project.kind {
        case .image:
            guard let originalEntry,
                  let source = files.first(where: { $0.relativePath == originalEntry }) else {
                throw NativeCompanionCatalogError.unsafeItem(
                    "The wallpaper has no safe mobile media entry."
                )
            }
            mobileKind = .image
            if let portrait = try? mobilePortraitSnapshot(source, itemID: itemID) {
                mobileMedia = portrait
            } else {
                mobileMedia = try remap(
                    source,
                    itemID: itemID,
                    targetName: Self.mobileMediaName(for: source.relativePath)
                )
            }
        case .video:
            guard let originalEntry,
                  let source = files.first(where: { $0.relativePath == originalEntry }) else {
                throw NativeCompanionCatalogError.unsafeItem(
                    "The wallpaper has no safe mobile media entry."
                )
            }
            mobileKind = .video
            mobileMedia = try remap(
                source,
                itemID: itemID,
                targetName: Self.mobileMediaName(for: source.relativePath)
            )
        case .scene, .web:
            mobileKind = .image
            let renderedURL = SystemWallpaperSynchronizer.renderedSnapshotURL(
                projectID: project.id,
                cacheDirectoryURL: KEIRAFileSystemPaths.current.systemWallpaperSnapshotsDirectory
            )
            if let rendered = try? externalSnapshot(
                at: renderedURL,
                itemID: itemID,
                targetName: "wallpaper.png"
            ) {
                mobileMedia = (try? mobilePortraitSnapshot(rendered, itemID: itemID)) ?? rendered
            } else {
                throw NativeCompanionCatalogError.unsafeItem(
                    "The Scene or Web wallpaper has not been rendered by Keira's desktop engine."
                )
            }
        case .application, .unknown:
            throw NativeCompanionCatalogError.unsafeItem(
                "The wallpaper type cannot be rendered safely on iPhone."
            )
        }
        }

        var renditionFiles = [mobileMedia]
        if mobileKind == .video,
           let originalPreview,
           let previewSource = files.first(where: { $0.relativePath == originalPreview }),
           previewSource.sha256 != mobileMedia.sha256 {
            renditionFiles.append(try remap(
                previewSource,
                itemID: itemID,
                targetName: Self.mobilePreviewName(for: previewSource.relativePath)
            ))
        }
        let previewName = renditionFiles.dropFirst().first?.relativePath ?? mobileMedia.relativePath
        let mobileProjectData = try Self.mobileProjectData(
            project: project,
            kind: mobileKind,
            mediaName: mobileMedia.relativePath,
            previewName: previewName
        )
        let mobileManifest = try inlineSnapshot(
            data: mobileProjectData,
            template: originalManifest,
            itemID: itemID,
            targetName: "project.json"
        )
        renditionFiles.insert(mobileManifest, at: 0)
        renditionFiles.sort { $0.relativePath < $1.relativePath }
        let renditionTotal = renditionFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
        guard renditionTotal <= Self.maximumItemBytes else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The mobile rendition exceeds the 12 GiB transfer limit."
            )
        }
        var completedBefore: Int64 = 0
        renditionFiles = renditionFiles.map { snapshot in
            defer { completedBefore += snapshot.sizeBytes }
            return snapshot.reportingTransferProgress(
                completedBeforeBytes: completedBefore,
                totalBytes: renditionTotal
            )
        }
        let manifestFiles = renditionFiles.map {
            NativeManifestFile(
                path: $0.relativePath,
                sizeBytes: $0.sizeBytes,
                modifiedAtMs: $0.modifiedAtMilliseconds,
                sha256: $0.sha256,
                downloadPath: $0.downloadPath
            )
        }
        let manifestID = Self.snapshotIdentifier(renditionFiles)
        let timeUpdated = String(renditionFiles.map(\.modifiedAtMilliseconds).max() ?? 0)
            .dropLast(3)
        let item = NativeManifestItem(
            id: itemID,
            title: boundedUTF8(project.title, maximumBytes: 512),
            description: boundedUTF8(project.description, maximumBytes: 4 * 1_024),
            type: project.kind.rawValue,
            contentRating: boundedUTF8(
                project.contentRating.title.lowercased(),
                maximumBytes: 32
            ) ?? "mature",
            entrypoint: mobileMedia.relativePath,
            preview: previewName,
            mobileType: mobileKind.rawValue,
            mobileOptimized: true,
            manifestId: manifestID,
            timeUpdated: timeUpdated.isEmpty ? "0" : String(timeUpdated),
            fileCount: manifestFiles.count,
            sizeBytes: renditionTotal,
            files: manifestFiles
        )
        return BuiltItem(manifest: item, files: renditionFiles)
    }

    private func remap(
        _ source: NativeCompanionFileSnapshot,
        itemID: String,
        targetName: String
    ) throws -> NativeCompanionFileSnapshot {
        NativeCompanionFileSnapshot(
            itemID: itemID,
            relativePath: targetName,
            components: source.components,
            rootURL: source.rootURL,
            rootFingerprint: source.rootFingerprint,
            fingerprint: source.fingerprint,
            sizeBytes: source.sizeBytes,
            modifiedAtMilliseconds: source.modifiedAtMilliseconds,
            sha256: source.sha256,
            downloadPath: try Self.downloadPath(itemID: itemID, components: [targetName]),
            inlineData: nil,
            transferCompletedBeforeBytes: 0,
            transferTotalBytes: source.sizeBytes
        )
    }

    private func inlineSnapshot(
        data: Data,
        template: NativeCompanionFileSnapshot,
        itemID: String,
        targetName: String
    ) throws -> NativeCompanionFileSnapshot {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return NativeCompanionFileSnapshot(
            itemID: itemID,
            relativePath: targetName,
            components: template.components,
            rootURL: template.rootURL,
            rootFingerprint: template.rootFingerprint,
            fingerprint: template.fingerprint,
            sizeBytes: Int64(data.count),
            modifiedAtMilliseconds: template.modifiedAtMilliseconds,
            sha256: digest,
            downloadPath: try Self.downloadPath(itemID: itemID, components: [targetName]),
            inlineData: data,
            transferCompletedBeforeBytes: 0,
            transferTotalBytes: Int64(data.count)
        )
    }

    /// Mobile stills are exported at the native portrait pixel geometry of the
    /// current Keira iPhone target instead of forwarding Wallpaper Engine's
    /// commonly square Workshop thumbnail. The original image is decoded from
    /// the already validated descriptor, bounded, center-cropped with aspect
    /// fill, and encoded as an opaque high-quality JPEG.
    private func mobilePortraitSnapshot(
        _ source: NativeCompanionFileSnapshot,
        itemID: String
    ) throws -> NativeCompanionFileSnapshot {
        guard source.sizeBytes > 0,
              source.sizeBytes <= Self.maximumPortraitSourceBytes,
              source.inlineData == nil else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The mobile still source exceeds the bounded image preparation limit."
            )
        }
        let opened = try NativeCompanionFileAccess.openValidatedFile(source)
        defer { Darwin.close(opened.descriptor) }
        let sourceData = try Self.readExactData(
            descriptor: opened.descriptor,
            expected: opened.fingerprint,
            maximumBytes: Self.maximumPortraitSourceBytes
        )
        guard let imageSource = CGImageSourceCreateWithData(
            sourceData as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ), CGImageSourceGetCount(imageSource) > 0,
        let image = CGImageSourceCreateThumbnailAtIndex(
            imageSource,
            min(CGImageSourceGetPrimaryImageIndex(imageSource), CGImageSourceGetCount(imageSource) - 1),
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(Self.mobilePixelWidth, Self.mobilePixelHeight) * 2,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary
        ) else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The wallpaper image could not be decoded for the iPhone rendition."
            )
        }

        guard let context = CGContext(
            data: nil,
            width: Self.mobilePixelWidth,
            height: Self.mobilePixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw NativeCompanionCatalogError.filesystem(
                "Keira could not create the iPhone portrait canvas."
            )
        }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(
            x: 0,
            y: 0,
            width: Self.mobilePixelWidth,
            height: Self.mobilePixelHeight
        ))
        let sourceSize = CGSize(width: image.width, height: image.height)
        let targetSize = CGSize(width: Self.mobilePixelWidth, height: Self.mobilePixelHeight)
        let scale = max(targetSize.width / sourceSize.width, targetSize.height / sourceSize.height)
        let drawSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        context.draw(image, in: CGRect(
            x: (targetSize.width - drawSize.width) / 2,
            y: (targetSize.height - drawSize.height) / 2,
            width: drawSize.width,
            height: drawSize.height
        ))
        guard let rendered = context.makeImage() else {
            throw NativeCompanionCatalogError.filesystem(
                "Keira could not finish the iPhone portrait canvas."
            )
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw NativeCompanionCatalogError.filesystem(
                "Keira could not create the iPhone image encoder."
            )
        }
        CGImageDestinationAddImage(
            destination,
            rendered,
            [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw NativeCompanionCatalogError.filesystem(
                "Keira could not encode the iPhone portrait image."
            )
        }
        return try inlineSnapshot(
            data: output as Data,
            template: source,
            itemID: itemID,
            targetName: "wallpaper.jpg"
        )
    }

    private static func readExactData(
        descriptor: Int32,
        expected: NativeCompanionFileFingerprint,
        maximumBytes: Int64
    ) throws -> Data {
        guard expected.size > 0,
              expected.size <= maximumBytes,
              expected.size <= Int64(Int.max) else {
            throw NativeCompanionCatalogError.fileChanged
        }
        var data = Data(count: Int(expected.size))
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeMutableBytes { bytes in
                Darwin.pread(
                    descriptor,
                    bytes.baseAddress?.advanced(by: offset),
                    bytes.count - offset,
                    off_t(offset)
                )
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw NativeCompanionCatalogError.fileChanged
            }
            guard count > 0 else { throw NativeCompanionCatalogError.fileChanged }
            offset += count
        }
        var after = stat()
        guard Darwin.fstat(descriptor, &after) == 0,
              NativeCompanionFileFingerprint(stat: after) == expected else {
            throw NativeCompanionCatalogError.fileChanged
        }
        return data
    }

    private static func isDecodableCatalogPreview(
        _ snapshot: NativeCompanionFileSnapshot
    ) -> Bool {
        guard snapshot.inlineData == nil,
              snapshot.sizeBytes > 0,
              snapshot.sizeBytes <= maximumCatalogPreviewBytes,
              let opened = try? NativeCompanionFileAccess.openValidatedFile(snapshot) else {
            return false
        }
        defer { Darwin.close(opened.descriptor) }
        guard let data = try? readExactData(
            descriptor: opened.descriptor,
            expected: opened.fingerprint,
            maximumBytes: maximumCatalogPreviewBytes
        ), let source = CGImageSourceCreateWithData(
            data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ), CGImageSourceGetCount(source) > 0,
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? [CFString: Any],
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
        width > 0, height > 0,
        width <= 16_384, height <= 16_384 else { return false }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && pixels <= maximumCatalogPreviewPixels
    }

    private func externalSnapshot(
        at fileURL: URL,
        itemID: String,
        targetName: String
    ) throws -> NativeCompanionFileSnapshot {
        let rootURL = fileURL.deletingLastPathComponent().standardizedFileURL
        let root = try NativeCompanionFileAccess.openRoot(rootURL)
        defer { Darwin.close(root.descriptor) }
        let name = fileURL.lastPathComponent
        let inspected = try NativeCompanionFileAccess.inspectEntry(
            parentDescriptor: root.descriptor,
            name: name
        )
        guard inspected.kind == .regularFile else {
            throw NativeCompanionCatalogError.fileChanged
        }
        let opened = try NativeCompanionFileAccess.openRegularFileEntry(
            parentDescriptor: root.descriptor,
            name: name,
            expected: inspected.fingerprint
        )
        defer { Darwin.close(opened.descriptor) }
        guard opened.fingerprint.size > 0,
              opened.fingerprint.size <= Self.maximumFileBytes else {
            throw NativeCompanionCatalogError.fileChanged
        }
        let digest: String
        if let cached = digestCache.value(for: opened.fingerprint) {
            digest = cached
        } else {
            digest = try Self.sha256(descriptor: opened.descriptor, expected: opened.fingerprint)
            digestCache.insert(digest, for: opened.fingerprint)
        }
        return NativeCompanionFileSnapshot(
            itemID: itemID,
            relativePath: targetName,
            components: [name],
            rootURL: rootURL,
            rootFingerprint: root.fingerprint,
            fingerprint: opened.fingerprint,
            sizeBytes: opened.fingerprint.size,
            modifiedAtMilliseconds: try Self.modifiedAtMilliseconds(opened.fingerprint),
            sha256: digest,
            downloadPath: try Self.downloadPath(itemID: itemID, components: [targetName]),
            inlineData: nil,
            transferCompletedBeforeBytes: 0,
            transferTotalBytes: opened.fingerprint.size
        )
    }

    private static func mobileMediaName(for sourcePath: String) -> String {
        let ext = URL(fileURLWithPath: sourcePath).pathExtension.lowercased()
        let portable = ext.isEmpty || ext.utf8.count > 12 || !ext.allSatisfy({ $0.isLetter || $0.isNumber })
            ? "bin"
            : ext
        return "wallpaper.\(portable)"
    }

    private static func mobilePreviewName(for sourcePath: String) -> String {
        let ext = URL(fileURLWithPath: sourcePath).pathExtension.lowercased()
        let portable = ext.isEmpty || ext.utf8.count > 12 || !ext.allSatisfy({ $0.isLetter || $0.isNumber })
            ? "jpg"
            : ext
        return "preview.\(portable)"
    }

    private static func mobileProjectData(
        project: WallpaperProject,
        kind: WallpaperKind,
        mediaName: String,
        previewName: String
    ) throws -> Data {
        var object: [String: Any] = [
            "title": boundedUTF8(project.title, maximumBytes: 512) ?? "Wallpaper",
            "type": kind.rawValue,
            "file": mediaName,
            "preview": previewName,
            "workshopid": project.workshopID ?? "",
            "contentrating": project.contentRating.title.lowercased(),
            "keiraMobileRendition": true,
            "sourceType": project.kind.rawValue,
        ]
        if let description = boundedUTF8(project.description, maximumBytes: 4 * 1_024) {
            object["description"] = description
        }
        if !project.tags.isEmpty {
            object["tags"] = Array(project.tags.prefix(128))
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func validate(segment: String) throws {
        guard !segment.isEmpty,
              segment != ".",
              segment != "..",
              !segment.contains("/"),
              !segment.contains("\\"),
              !segment.contains(":"),
              !segment.contains("\0"),
              segment.utf8.count <= Self.maximumSegmentBytes else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The wallpaper contains a non-portable path."
            )
        }
    }

    private static func downloadPath(itemID: String, components: [String]) throws -> String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        let encoded = components.map {
            $0.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        }.joined(separator: "/")
        let path = "/v1/items/\(itemID)/files/\(encoded)"
        guard path.utf8.count <= maximumDownloadPathBytes else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The wallpaper contains an overlong encoded path."
            )
        }
        return path
    }

    private static func sha256(
        descriptor: Int32,
        expected: NativeCompanionFileFingerprint
    ) throws -> String {
        guard Darwin.lseek(descriptor, 0, SEEK_SET) >= 0 else {
            throw NativeCompanionCatalogError.fileChanged
        }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1_024 * 1_024)
        var total: Int64 = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress, bytes.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw NativeCompanionCatalogError.fileChanged
            }
            if count == 0 { break }
            total += Int64(count)
            hasher.update(data: Data(buffer.prefix(count)))
        }
        var after = stat()
        guard Darwin.fstat(descriptor, &after) == 0,
              NativeCompanionFileFingerprint(stat: after) == expected,
              total == expected.size else {
            throw NativeCompanionCatalogError.fileChanged
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func modifiedAtMilliseconds(
        _ fingerprint: NativeCompanionFileFingerprint
    ) throws -> Int64 {
        guard fingerprint.modificationSeconds >= 0,
              fingerprint.modificationNanoseconds >= 0 else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The wallpaper contains a non-portable timestamp."
            )
        }
        let (seconds, overflow) = fingerprint.modificationSeconds
            .multipliedReportingOverflow(by: 1_000)
        guard !overflow else {
            throw NativeCompanionCatalogError.unsafeItem(
                "The wallpaper contains a non-portable timestamp."
            )
        }
        return seconds + fingerprint.modificationNanoseconds / 1_000_000
    }

    private static func snapshotIdentifier(_ files: [NativeCompanionFileSnapshot]) -> String {
        var hasher = SHA256()
        for file in files {
            hasher.update(data: Data(file.relativePath.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(file.sha256.utf8))
            hasher.update(data: Data("\(file.sizeBytes):\(file.modifiedAtMilliseconds)".utf8))
            hasher.update(data: Data([0]))
        }
        let digest = Array(hasher.finalize())
        var value: UInt64 = 0
        for byte in digest.prefix(8) {
            value = (value << 8) | UInt64(byte)
        }
        return String(value == 0 ? 1 : value)
    }

    private static func relativePath(
        _ fileURL: URL?,
        root: URL,
        availablePaths: Set<String>
    ) -> String? {
        guard let fileURL else { return nil }
        let rootComponents = root.standardizedFileURL.pathComponents
        let fileComponents = fileURL.standardizedFileURL.pathComponents
        guard fileComponents.starts(with: rootComponents),
              fileComponents.count > rootComponents.count else { return nil }
        let relative = fileComponents.dropFirst(rootComponents.count).joined(separator: "/")
        return availablePaths.contains(relative) ? relative : nil
    }

    private static func compareProjectIDs(_ lhs: WallpaperProject, _ rhs: WallpaperProject) -> Bool {
        let left = lhs.workshopID ?? ""
        let right = rhs.workshopID ?? ""
        return left.count == right.count ? left < right : left.count < right.count
    }

    private static func isCanonicalUInt64(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.first != "0",
              value.count <= 20,
              value.allSatisfy(\.isNumber),
              UInt64(value) != nil else { return false }
        return true
    }

    private func boundedUTF8(_ value: String?, maximumBytes: Int) -> String? {
        Self.boundedUTF8(value, maximumBytes: maximumBytes)
    }

    private static func boundedUTF8(_ value: String?, maximumBytes: Int) -> String? {
        guard let value else { return nil }
        let normalized = value.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        var result = ""
        for scalar in normalized.unicodeScalars {
            let candidate = result + String(scalar)
            guard candidate.utf8.count <= maximumBytes else { break }
            result = candidate
        }
        return result.isEmpty ? nil : result
    }

    private func finalWarnings(
        _ warnings: [NativeManifestWarning],
        omittedItems: Bool,
        omittedWarnings: Bool
    ) -> [NativeManifestWarning] {
        var result: [NativeManifestWarning] = []
        if omittedItems {
            result.append(NativeManifestWarning(
                code: "MANIFEST_ITEMS_OMITTED",
                itemId: nil,
                message: "One or more installed items were omitted to keep the manifest within its size limit."
            ))
        }
        result.append(contentsOf: warnings)
        if omittedWarnings {
            result.append(NativeManifestWarning(
                code: "MANIFEST_WARNINGS_OMITTED",
                itemId: nil,
                message: "One or more catalog warnings were omitted to keep the manifest within its size limit."
            ))
        }
        return result
    }

    private static func encodedManifest(_ manifest: NativeManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(manifest)
        data.append(0x0A)
        return data
    }

    private static func encodedFragmentSize<T: Encodable>(_ value: T) throws -> Int {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value).count
    }
}

enum NativeCompanionFileAccess {
    enum EntryKind: Equatable, Sendable {
        case directory
        case regularFile
        case symbolicLink
        case other
    }

    struct OpenedFile {
        let descriptor: Int32
        let fingerprint: NativeCompanionFileFingerprint
    }

    struct InspectedEntry {
        let kind: EntryKind
        let fingerprint: NativeCompanionFileFingerprint
    }

    static func forEachDirectoryEntry(
        descriptor: Int32,
        body: (String) throws -> Void
    ) throws {
        let duplicatedDescriptor = Darwin.dup(descriptor)
        guard duplicatedDescriptor >= 0 else {
            throw NativeCompanionCatalogError.fileChanged
        }
        _ = Darwin.fcntl(duplicatedDescriptor, F_SETFD, FD_CLOEXEC)
        guard let directory = Darwin.fdopendir(duplicatedDescriptor) else {
            Darwin.close(duplicatedDescriptor)
            throw NativeCompanionCatalogError.fileChanged
        }
        defer { Darwin.closedir(directory) }

        while true {
            errno = 0
            guard let entry = Darwin.readdir(directory) else {
                guard errno == 0 else { throw NativeCompanionCatalogError.fileChanged }
                return
            }
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer -> String? in
                pointer.withMemoryRebound(
                    to: CChar.self,
                    capacity: Int(MAXNAMLEN) + 1
                ) { String(validatingCString: $0) }
            }
            guard let name else { throw NativeCompanionCatalogError.fileChanged }
            if name == "." || name == ".." { continue }
            try body(name)
        }
    }

    static func inspectEntry(parentDescriptor: Int32, name: String) throws -> InspectedEntry {
        var info = stat()
        let result = name.withCString {
            Darwin.fstatat(parentDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
        }
        guard result == 0 else { throw NativeCompanionCatalogError.fileChanged }
        let kind: EntryKind
        switch info.st_mode & S_IFMT {
        case S_IFDIR: kind = .directory
        case S_IFREG: kind = .regularFile
        case S_IFLNK: kind = .symbolicLink
        default: kind = .other
        }
        return InspectedEntry(
            kind: kind,
            fingerprint: NativeCompanionFileFingerprint(stat: info)
        )
    }

    static func openDirectoryEntry(
        parentDescriptor: Int32,
        name: String,
        expected: NativeCompanionFileFingerprint
    ) throws -> OpenedFile {
        try openEntry(
            parentDescriptor: parentDescriptor,
            name: name,
            expected: expected,
            expectedKind: .directory
        )
    }

    static func openRegularFileEntry(
        parentDescriptor: Int32,
        name: String,
        expected: NativeCompanionFileFingerprint
    ) throws -> OpenedFile {
        try openEntry(
            parentDescriptor: parentDescriptor,
            name: name,
            expected: expected,
            expectedKind: .regularFile
        )
    }

    static func fingerprint(
        descriptor: Int32,
        expectedKind: EntryKind
    ) throws -> NativeCompanionFileFingerprint {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              kind(for: info.st_mode) == expectedKind else {
            throw NativeCompanionCatalogError.fileChanged
        }
        return NativeCompanionFileFingerprint(stat: info)
    }

    private static func openEntry(
        parentDescriptor: Int32,
        name: String,
        expected: NativeCompanionFileFingerprint,
        expectedKind: EntryKind
    ) throws -> OpenedFile {
        let directoryFlag = expectedKind == .directory ? O_DIRECTORY : 0
        let descriptor = name.withCString {
            Darwin.openat(
                parentDescriptor,
                $0,
                O_RDONLY | directoryFlag | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard descriptor >= 0 else { throw NativeCompanionCatalogError.fileChanged }
        do {
            let actual = try fingerprint(descriptor: descriptor, expectedKind: expectedKind)
            guard actual == expected else { throw NativeCompanionCatalogError.fileChanged }
            return OpenedFile(descriptor: descriptor, fingerprint: actual)
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    private static func kind(for mode: mode_t) -> EntryKind {
        switch mode & S_IFMT {
        case S_IFDIR: .directory
        case S_IFREG: .regularFile
        case S_IFLNK: .symbolicLink
        default: .other
        }
    }

    static func openRoot(_ rootURL: URL) throws -> OpenedFile {
        let descriptor = Darwin.open(
            rootURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard descriptor >= 0 else { throw NativeCompanionCatalogError.fileChanged }
        do {
            var info = stat()
            guard Darwin.fstat(descriptor, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR else {
                throw NativeCompanionCatalogError.fileChanged
            }
            return OpenedFile(
                descriptor: descriptor,
                fingerprint: NativeCompanionFileFingerprint(stat: info)
            )
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    static func openFile(
        rootURL: URL,
        expectedRoot: NativeCompanionFileFingerprint,
        components: [String]
    ) throws -> OpenedFile {
        guard !components.isEmpty else { throw NativeCompanionCatalogError.fileChanged }
        let root = try openRoot(rootURL)
        guard root.fingerprint == expectedRoot else {
            Darwin.close(root.descriptor)
            throw NativeCompanionCatalogError.fileChanged
        }

        var parentDescriptor = root.descriptor
        do {
            for component in components.dropLast() {
                let next = component.withCString {
                    Darwin.openat(
                        parentDescriptor,
                        $0,
                        O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                    )
                }
                guard next >= 0 else { throw NativeCompanionCatalogError.fileChanged }
                Darwin.close(parentDescriptor)
                parentDescriptor = next
            }
            let final = components[components.index(before: components.endIndex)].withCString {
                Darwin.openat(parentDescriptor, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            }
            guard final >= 0 else { throw NativeCompanionCatalogError.fileChanged }
            Darwin.close(parentDescriptor)
            parentDescriptor = -1

            var info = stat()
            guard Darwin.fstat(final, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG else {
                Darwin.close(final)
                throw NativeCompanionCatalogError.fileChanged
            }
            return OpenedFile(
                descriptor: final,
                fingerprint: NativeCompanionFileFingerprint(stat: info)
            )
        } catch {
            if parentDescriptor >= 0 { Darwin.close(parentDescriptor) }
            throw error
        }
    }

    static func openValidatedFile(_ snapshot: NativeCompanionFileSnapshot) throws -> OpenedFile {
        guard snapshot.inlineData == nil else {
            throw NativeCompanionCatalogError.fileChanged
        }
        let opened = try openFile(
            rootURL: snapshot.rootURL,
            expectedRoot: snapshot.rootFingerprint,
            components: snapshot.components
        )
        guard opened.fingerprint == snapshot.fingerprint else {
            Darwin.close(opened.descriptor)
            throw NativeCompanionCatalogError.fileChanged
        }
        return opened
    }
}

struct BuiltItem: Sendable {
    let manifest: NativeManifestItem
    let files: [NativeCompanionFileSnapshot]
}

struct NativeManifest: Encodable, Sendable {
    let protocolVersion: Int
    let appId: String
    let generatedAt: String
    let items: [NativeManifestItem]
    let warnings: [NativeManifestWarning]
}

struct NativeManifestWarning: Encodable, Sendable {
    let code: String
    let itemId: String?
    let message: String
}

struct NativeManifestItem: Encodable, Sendable {
    let id: String
    let title: String?
    let description: String?
    let type: String?
    let contentRating: String
    let entrypoint: String?
    let preview: String?
    let mobileType: String
    let mobileOptimized: Bool
    let manifestId: String
    let timeUpdated: String
    let fileCount: Int
    let sizeBytes: Int64
    let files: [NativeManifestFile]
}

struct NativeManifestFile: Encodable, Sendable {
    let path: String
    let sizeBytes: Int64
    let modifiedAtMs: Int64
    let sha256: String
    let downloadPath: String
}
