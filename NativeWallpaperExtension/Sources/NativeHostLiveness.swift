import Foundation
import os

/// A provider session that the extension has successfully installed into one of
/// its own wallpaper contexts. The companion app uses this acknowledgement to
/// distinguish "the provider published a surface" from "WallpaperAgent is
/// actually hosting that surface through the extension".
struct HostedSceneAcknowledgement: Codable, Hashable, Sendable {
    let entryID: String
    let sessionToken: String
    let providerPID: Int32
    let surfaceID: UInt32
    let isPreview: Bool
}

/// Exact immutable media generation that a ready context has installed. Entry
/// IDs are deterministic across republishes, so they cannot distinguish a new
/// file from the previous clip or still that the context may still be showing.
struct HostedMediaAcknowledgement: Codable, Hashable, Sendable {
    let entryID: String
    let filename: String
    let isPreview: Bool
}

/// Immutable state captured under `WallpaperState`'s lock before doing file IO.
/// `revision` is process-local and intentionally not encoded; it only prevents
/// a delayed writer from replacing a receipt produced by a newer state change.
struct NativeHostLivenessSnapshot: Sendable {
    let revision: UInt64
    let activeContextCount: Int
    let activeDesktopContextCount: Int
    let activeEntryIDs: [String]
    let activeNonPreviewEntryIDs: [String]
    let hostedMedia: [HostedMediaAcknowledgement]
    let hostedScenes: [HostedSceneAcknowledgement]
}

/// Atomic extension -> app liveness handoff.
///
/// `updatedAt` is encoded as an ISO-8601 string (rather than Foundation's
/// reference-date number) so the on-disk contract is both app-readable and
/// directly useful during diagnostics. Consumers reject an implausibly future
/// timestamp or a receipt whose `extensionPID` is no longer alive; a healthy
/// unchanged context may legitimately retain the same receipt for days.
enum NativeHostLivenessReceipt {
    private struct Receipt: Encodable {
        let schemaVersion: Int
        let extensionPID: Int32
        let updatedAt: Date
        let activeContextCount: Int
        let activeDesktopContextCount: Int
        let activeEntryIDs: [String]
        let activeNonPreviewEntryIDs: [String]
        let hostedMedia: [HostedMediaAcknowledgement]
        let hostedScenes: [HostedSceneAcknowledgement]
    }

    private struct WriterState {
        var latestRevision: UInt64?
    }

    private static let writerLock = OSAllocatedUnfairLock(initialState: WriterState())

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
    }

    private static var receiptURL: URL {
        documentsURL.appendingPathComponent("native-host-liveness.json")
    }

    static func publish(_ snapshot: NativeHostLivenessSnapshot) {
        writerLock.withLock { writer in
            if let latestRevision = writer.latestRevision,
               snapshot.revision < latestRevision {
                return
            }
            // Claim the revision before IO. If this write fails, a delayed older
            // snapshot must still not replace the last truthful receipt with
            // state that predates the failed newer transition.
            writer.latestRevision = snapshot.revision

            let receipt = Receipt(
                schemaVersion: 2,
                extensionPID: ProcessInfo.processInfo.processIdentifier,
                updatedAt: Date(),
                activeContextCount: snapshot.activeContextCount,
                activeDesktopContextCount: snapshot.activeDesktopContextCount,
                activeEntryIDs: snapshot.activeEntryIDs,
                activeNonPreviewEntryIDs: snapshot.activeNonPreviewEntryIDs,
                hostedMedia: snapshot.hostedMedia,
                hostedScenes: snapshot.hostedScenes
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]

            do {
                try FileManager.default.createDirectory(
                    at: documentsURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try encoder.encode(receipt).write(to: receiptURL, options: .atomic)
            } catch {
                extensionLog("[NativeHostLiveness] Failed to publish receipt: \(error)")
            }
        }
    }
}
