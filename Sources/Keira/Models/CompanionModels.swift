import Foundation

/// A protocol-v1 library snapshot published by the Keira Windows companion.
public struct CompanionManifest: Decodable, Equatable, Sendable {
    public let protocolVersion: Int
    public let appId: String
    public let generatedAt: String
    public let items: [CompanionManifestItem]
    public let warnings: [CompanionManifestWarning]
}

public struct CompanionManifestWarning: Decodable, Equatable, Sendable {
    public let code: String
    public let itemId: String?
    public let message: String
}

public struct CompanionManifestItem: Decodable, Equatable, Sendable {
    public let id: String
    public let title: String?
    public let type: String?
    public let entrypoint: String?
    public let preview: String?
    public let manifestId: String
    public let timeUpdated: String
    public let fileCount: Int
    public let sizeBytes: Int64
    public let files: [CompanionManifestFile]
}

public struct CompanionManifestFile: Decodable, Equatable, Sendable {
    public let path: String
    public let sizeBytes: Int64
    public let modifiedAtMs: Int64
    public let downloadPath: String
}

public struct CompanionSyncProgress: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case fetchingManifest
        case downloading
        case verifyingManifest
        case installing
        case complete
    }

    public let phase: Phase
    public let itemID: String?
    public let completedBytes: Int64
    public let totalBytes: Int64

    public init(
        phase: Phase,
        itemID: String? = nil,
        completedBytes: Int64 = 0,
        totalBytes: Int64 = 0
    ) {
        self.phase = phase
        self.itemID = itemID
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
    }
}

public struct CompanionSyncReport: Equatable, Sendable {
    public let manifest: CompanionManifest
    public let installedItemIDs: [String]
    public let unchangedItemIDs: [String]

    public init(
        manifest: CompanionManifest,
        installedItemIDs: [String],
        unchangedItemIDs: [String]
    ) {
        self.manifest = manifest
        self.installedItemIDs = installedItemIDs
        self.unchangedItemIDs = unchangedItemIDs
    }
}
