import Foundation

public struct CompanionManifest: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let appId: String
    public let generatedAt: String
    public let items: [CompanionManifestItem]
    public let warnings: [CompanionManifestWarning]

    public init(
        protocolVersion: Int,
        appId: String,
        generatedAt: String,
        items: [CompanionManifestItem],
        warnings: [CompanionManifestWarning]
    ) {
        self.protocolVersion = protocolVersion
        self.appId = appId
        self.generatedAt = generatedAt
        self.items = items
        self.warnings = warnings
    }
}

public struct CompanionManifestWarning: Codable, Equatable, Sendable {
    public let code: String
    public let itemId: String?
    public let message: String
}

public struct CompanionManifestItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String?
    public let type: String?
    public let contentRating: String?
    public let description: String?
    public let entrypoint: String?
    public let preview: String?
    public let mobileType: String?
    public let mobileOptimized: Bool?
    public let manifestId: String
    public let timeUpdated: String
    public let fileCount: Int
    public let sizeBytes: Int64
    public let files: [CompanionManifestFile]

    public init(
        id: String,
        title: String? = nil,
        type: String? = nil,
        contentRating: String? = nil,
        description: String? = nil,
        entrypoint: String? = nil,
        preview: String? = nil,
        mobileType: String? = nil,
        mobileOptimized: Bool? = nil,
        manifestId: String,
        timeUpdated: String,
        fileCount: Int,
        sizeBytes: Int64,
        files: [CompanionManifestFile]
    ) {
        self.id = id
        self.title = title
        self.type = type
        self.contentRating = contentRating
        self.description = description
        self.entrypoint = entrypoint
        self.preview = preview
        self.mobileType = mobileType
        self.mobileOptimized = mobileOptimized
        self.manifestId = manifestId
        self.timeUpdated = timeUpdated
        self.fileCount = fileCount
        self.sizeBytes = sizeBytes
        self.files = files
    }
}

public struct CompanionManifestFile: Codable, Equatable, Sendable {
    public let path: String
    public let sizeBytes: Int64
    public let modifiedAtMs: Int64
    public let sha256: String
    public let downloadPath: String

    public init(
        path: String,
        sizeBytes: Int64,
        modifiedAtMs: Int64,
        sha256: String,
        downloadPath: String
    ) {
        self.path = path
        self.sizeBytes = sizeBytes
        self.modifiedAtMs = modifiedAtMs
        self.sha256 = sha256
        self.downloadPath = downloadPath
    }
}

public enum CompanionAcquisitionState: String, Codable, Sendable {
    case queued
    case rendering
    case waitingForSteam
    case failed
    case available
    case unsupported
}

public struct CompanionAcquisition: Sendable {
    public let itemID: WorkshopIdentifier
    public let state: CompanionAcquisitionState
    public let workshopURL: URL
    public let message: String?

    public init(itemID: WorkshopIdentifier, state: CompanionAcquisitionState, workshopURL: URL, message: String? = nil) {
        self.itemID = itemID
        self.state = state
        self.workshopURL = workshopURL
        self.message = message
    }
}

public struct CompanionSyncProgress: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case requestingDesktop
        case waitingForSteam
        case fetchingManifest
        case downloading
        case verifying
        case installing
        case complete
        case failed
    }

    public let phase: Phase
    public let itemID: String
    public let completedBytes: Int64
    public let totalBytes: Int64

    public init(phase: Phase, itemID: String, completedBytes: Int64, totalBytes: Int64) {
        self.phase = phase
        self.itemID = itemID
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }
}

public struct CompanionTransferPolicy: Sendable {
    public var maximumManifestBytes: Int
    public var maximumItemBytes: Int64
    public var maximumFileBytes: Int64
    public var maximumFileCount: Int

    public init(
        maximumManifestBytes: Int = 16 * 1_024 * 1_024,
        maximumItemBytes: Int64 = 12 * 1_024 * 1_024 * 1_024,
        maximumFileBytes: Int64 = 8 * 1_024 * 1_024 * 1_024,
        maximumFileCount: Int = 100_000
    ) {
        self.maximumManifestBytes = maximumManifestBytes
        self.maximumItemBytes = maximumItemBytes
        self.maximumFileBytes = maximumFileBytes
        self.maximumFileCount = maximumFileCount
    }
}
