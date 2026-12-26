import AppKit
import AVFoundation
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
@preconcurrency import IOSurface
import OSLog
import UniformTypeIdentifiers

/// Publishes Keira projects to the Apple-private `com.apple.wallpaper`
/// ExtensionKit extension bundled on macOS 26+. This is deliberately isolated
/// from the public system-image and `.saver` integrations so an OS update can
/// disable it without breaking the supported fallback.
actor NativeWallpaperExtensionPublisher {
    private static let logger = Logger(
        subsystem: "com.keiraengine.keira",
        category: "NativeWallpaperRecovery"
    )
    static let extensionBundleIdentifier = "com.keiraengine.keira.wallpaper-extension"
    static let mainAppBundleIdentifier = "com.keiraengine.keira"
    static let providerHostBundleIdentifier = "com.keiraengine.keira.wallpaper-provider"
    static let libraryChangedNotification = "com.keiraengine.keira.wallpaper-extension.libraryChanged"
    static let selectionChangedNotification = "com.keiraengine.keira.wallpaper-extension.selectionChanged"
    static let preferencesChangedNotification = "com.keiraengine.keira.wallpaper-extension.prefsChanged"
    static let sceneHostReadinessPollIntervalMilliseconds = 100
    static let sceneHostReadinessTimeoutMilliseconds = 10_000
    static let videoPlayabilityProbeTimeoutMilliseconds = 3_000
    static let childProcessTimeoutMilliseconds = 15_000
    static let providerDiscoveryTimeoutMilliseconds = 15_000
    /// Legacy Scene fallback name written by builds before immutable media
    /// generations. Keep accepting it when reading an existing catalog so an
    /// upgrade does not discard the last rendered frame.
    static let sceneFallbackFilename = "last-frame.jpg"
    private var hasRegisteredBundledExtension = false
    private var publicationRevisions = PublicationRevisionTracker()
    private var activePublicationTransaction: ActivePublicationTransaction?

    struct SceneSession: Sendable {
        let entryID: String
        let sessionURL: URL
        let token: String
    }

    struct PublicationSource: Equatable, Sendable {
        let url: URL
        let kind: String?
    }

    struct PublicationResult: Equatable, Sendable {
        enum Activation: Equatable, Sendable {
            case live
            /// macOS still has Keira selected, but WallpaperAgent has not yet
            /// recreated a desktop context after login, restart, or an agent
            /// relaunch. This is already set up and needs no user action.
            case selected
            /// No usable system choices were available during login.
            case unconfirmed
            case activationRequired
        }

        let entryID: String
        let activation: Activation
    }

    struct ReusablePublication: Sendable {
        let sourceURL: URL
        var metadata: EntryMetadata
    }

    enum DesktopOwnership: Equatable, Sendable {
        case native
        case nonNative
        case unknown
    }

    /// Coordinates an unstructured operation and deadline without ever joining
    /// the loser. Structured task groups cannot provide a hard timeout here:
    /// leaving their scope waits for an AVFoundation load even after canceling
    /// it. This gate resumes exactly once and only retains the probe tasks while
    /// the race is pending.
    private final class FirstResultGate<Value: Sendable>: @unchecked Sendable {
        private enum Resolution {
            case value(Value?)
            case cancelled
        }

        private let lock = NSLock()
        private var resolution: Resolution?
        private var continuation: CheckedContinuation<Value?, any Error>?
        private var tasks: [Task<Void, Never>] = []

        func installContinuation(
            _ continuation: CheckedContinuation<Value?, any Error>
        ) {
            let existingResolution: Resolution?
            lock.lock()
            existingResolution = resolution
            if existingResolution == nil {
                self.continuation = continuation
            }
            lock.unlock()

            guard let existingResolution else { return }
            resume(continuation, with: existingResolution)
        }

        func installTasks(_ tasks: [Task<Void, Never>]) {
            let shouldCancel: Bool
            lock.lock()
            shouldCancel = resolution != nil
            if !shouldCancel {
                self.tasks.append(contentsOf: tasks)
            }
            lock.unlock()

            if shouldCancel {
                tasks.forEach { $0.cancel() }
            }
        }

        func resolve(_ value: Value?) {
            finish(with: .value(value))
        }

        func cancel() {
            finish(with: .cancelled)
        }

        private func finish(with resolution: Resolution) {
            let waitingContinuation: CheckedContinuation<Value?, any Error>?
            let tasksToCancel: [Task<Void, Never>]
            lock.lock()
            guard self.resolution == nil else {
                lock.unlock()
                return
            }
            self.resolution = resolution
            waitingContinuation = continuation
            continuation = nil
            tasksToCancel = tasks
            tasks.removeAll(keepingCapacity: false)
            lock.unlock()

            if let waitingContinuation {
                resume(waitingContinuation, with: resolution)
            }
            tasksToCancel.forEach { $0.cancel() }
        }

        private func resume(
            _ continuation: CheckedContinuation<Value?, any Error>,
            with resolution: Resolution
        ) {
            switch resolution {
            case let .value(value):
                continuation.resume(returning: value)
            case .cancelled:
                continuation.resume(throwing: CancellationError())
            }
        }
    }

    /// Stores a child-process exit observed before or after its async waiter is
    /// installed. `Process.terminationHandler` may run immediately for a short-
    /// lived tool, so the usual one-shot continuation alone has a launch race.
    private final class ProcessExitWaiter: @unchecked Sendable {
        private let lock = NSLock()
        private var status: Int32?
        private var continuation: CheckedContinuation<Int32, Never>?

        func finish(with status: Int32) {
            let waitingContinuation: CheckedContinuation<Int32, Never>?
            lock.lock()
            guard self.status == nil else {
                lock.unlock()
                return
            }
            self.status = status
            waitingContinuation = continuation
            continuation = nil
            lock.unlock()
            waitingContinuation?.resume(returning: status)
        }

        func value() async -> Int32 {
            await withCheckedContinuation { continuation in
                let existingStatus: Int32?
                lock.lock()
                existingStatus = status
                if existingStatus == nil {
                    self.continuation = continuation
                }
                lock.unlock()
                if let existingStatus {
                    continuation.resume(returning: existingStatus)
                }
            }
        }
    }

    struct NativeHostLiveness: Decodable, Sendable {
        struct HostedMedia: Decodable, Sendable {
            let entryID: String
            let filename: String
            let isPreview: Bool
        }

        struct HostedScene: Decodable, Sendable {
            let entryID: String
            let sessionToken: String
            let providerPID: Int32
            let surfaceID: UInt32
            let isPreview: Bool
        }

        let schemaVersion: Int
        let extensionPID: Int32
        let updatedAt: Date
        let activeContextCount: Int
        let activeDesktopContextCount: Int
        let activeEntryIDs: [String]
        let activeNonPreviewEntryIDs: [String]
        let hostedMedia: [HostedMedia]?
        let hostedScenes: [HostedScene]
    }

    /// Schema v1 predates preview/desktop separation and immutable-media
    /// acknowledgements. During an in-place app upgrade an already-running old
    /// extension can keep writing this shape until WallpaperAgent relaunches it.
    /// It is useful only as a conservative "some context is live" signal.
    private struct LegacyNativeHostLiveness: Decodable, Sendable {
        let schemaVersion: Int
        let extensionPID: Int32
        let updatedAt: Date
        let activeContextCount: Int
        let activeEntryIDs: [String]
    }

    // WallpaperAgent can retain a previous extension across a host upgrade.
    // Resolve this once for the lifetime of the host and its Scene helpers.
    nonisolated static let requiresFramedScenePixels: Bool = {
        guard isBundledAndSupported else { return false }
        // A fresh distribution has no installed extension until publication.
        // The packaged provider supports absolute framing from its first frame.
        if NativeWallpaperProviderInstaller.bundled != nil,
           !embeddedExtensionHasExpectedIdentity(in: containingAppURL) { return false }
        let info = Bundle(url: bundledExtensionURL)?.infoDictionary
        let absolute = info?["KeiraAbsoluteSceneFraming"] ?? info?["KEIRAAbsoluteSceneFraming"]
        return absolute as? Bool != true
    }()

    nonisolated static func compositorPresentation(
        _ value: WallpaperPresentation, kind: String?, framedScenePixels: Bool
    ) -> WallpaperPresentation {
        guard framedScenePixels, kind == "scene" else { return value }
        // Geometry is already in the IOSurface. Leave the extension in charge
        // of color and tint, and preserve the original values in the library.
        var result = value
        result.horizontalPosition = 0
        result.verticalPosition = 0
        result.zoom = 1
        result.isFlippedHorizontally = false
        return result
    }

    struct EntryMetadata: Codable, Equatable {
        var id: String
        var name: String
        var filename: String
        var kind: String?
        var duration: Double
        var fps: Double
        var resolution: CGSize
        var dateAdded: Date
        var scaling: String
        var horizontalPosition: Double?
        var verticalPosition: Double?
        var zoom: Double?
        var isFlippedHorizontally: Bool?
        var imageFilter: String? = nil
        var imageFilterStrength: Double? = nil
        var tintHex: String?
        var tintStrength: Double?
        var brightness: Double? = nil
        var contrast: Double? = nil
        var saturation: Double? = nil
        var hueShift: Double? = nil
        /// Full-quality still used for transition, snapshot, and playback
        /// failure without selecting macOS's static image provider.
        var fallbackFilename: String? = nil
        /// Stable identity of the original local media. Older catalogs omit
        /// this and receive one normal immutable-generation migration.
        var sourceFingerprint: String? = nil

        mutating func applyPresentation(_ presentation: WallpaperPresentation?) {
            horizontalPosition = presentation?.horizontalPosition
            verticalPosition = presentation?.verticalPosition
            zoom = presentation?.zoom
            isFlippedHorizontally = presentation?.isFlippedHorizontally
            imageFilter = presentation?.imageFilter.rawValue
            imageFilterStrength = presentation?.imageFilterStrength
            tintHex = presentation?.tintHex
            tintStrength = presentation?.tintStrength
            brightness = presentation?.brightness
            contrast = presentation?.contrast
            saturation = presentation?.saturation
            hueShift = presentation?.hueShift
        }
    }

    private struct MediaProbe: Sendable {
        let duration: Double
        let fps: Double
        let resolution: CGSize

        static let empty = MediaProbe(duration: 0, fps: 0, resolution: .zero)
    }

    private struct SceneRequest: Codable {
        let schemaVersion: Int
        let sessionToken: String
        let projectID: String
    }

    private struct SceneSessionDescriptor: Decodable {
        let schemaVersion: Int
        let providerPID: Int32
        let sessionToken: String
        let surfaceID: UInt32?
    }

    struct ActiveSelection: Codable {
        let schemaVersion: Int
        let entryID: String
        let updatedAt: Date
    }

    /// Exact last-known-good bytes retained while a replacement is being
    /// decoded and adopted by every live desktop context. The metadata is the
    /// catalog pointer, so it is always restored after its thumbnail.
    struct PublicationRollbackState: Sendable {
        let metadataData: Data?
        let thumbnailData: Data?
        let activeSelectionData: Data?
        let previousSourceURL: URL?
    }

    private struct ActivePublicationTransaction: Sendable {
        let revision: UInt64
        let entryDirectory: URL
        let destinationURL: URL
        let allowedRoot: URL
        let activeSelectionURL: URL
        let rollbackState: PublicationRollbackState
        var catalogMutationStarted: Bool
        var selectionMutationStarted: Bool
    }

    struct PublicationRevisionTracker: Sendable {
        private(set) var current: UInt64 = 0

        mutating func begin() -> UInt64 {
            current &+= 1
            if current == 0 { current = 1 }
            return current
        }

        func owns(_ revision: UInt64) -> Bool {
            revision != 0 && revision == current
        }
    }

    enum PublisherError: LocalizedError {
        case unavailable
        case missingSource
        case unsafeSource
        case sceneHostReadinessTimedOut
        case providerDiscoveryTimedOut
        case unplayableVideoWithoutFallback

        var errorDescription: String? {
            switch self {
            case .unavailable: "Native Lock Screen wallpapers require macOS 26 or newer and the bundled private extension."
            case .missingSource: "The wallpaper has no source that can be published to the Lock Screen."
            case .unsafeSource: "The wallpaper source is not a safe regular file."
            case .sceneHostReadinessTimedOut: "macOS did not make Keira's native wallpaper surface ready in time. The supported system wallpaper and screen saver fallbacks remain available."
            case .providerDiscoveryTimedOut: "macOS registered Keira's wallpaper extension but did not launch it for the Wallpaper picker. Reopen Wallpaper Settings and try Repair again."
            case .unplayableVideoWithoutFallback: "The video cannot be played by macOS and has no readable static preview for the Lock Screen."
            }
        }
    }

    func hasCachedSceneFallback(for projectID: String) -> Bool {
        let id = Self.entryID(for: projectID)
        return Self.cachedSceneFallbackURL(entryID: id, in: Self.entryDirectory(for: id)) != nil
    }

    @discardableResult
    func publish(
        project: WallpaperProject,
        representativeImageURL: URL? = nil,
        scaling: WallpaperScaling,
        presentation: WallpaperPresentation? = nil
    ) async throws -> PublicationResult {
        guard #available(macOS 26, *) else {
            throw PublisherError.unavailable
        }
        let revision = try beginPublication()
        try Task.checkCancellation()

        let entryID = Self.entryID(for: project.id)
        let entryDirectory = Self.entryDirectory(for: entryID)
        try Self.prepareManagedEntryDirectory(entryDirectory)

        let sourceURL: URL
        let kind: String?
        switch project.kind {
        case .video:
            let videoIsPlayable: Bool
            if let entryURL = project.entryURL {
                videoIsPlayable = try await Self.isPlayableVideo(at: entryURL)
            } else {
                videoIsPlayable = false
            }
            try requireCurrentPublication(revision)
            try Task.checkCancellation()
            let source = try Self.videoPublicationSource(
                entryURL: project.entryURL,
                videoIsPlayable: videoIsPlayable,
                representativeImageURL: representativeImageURL,
                previewURL: project.previewURL,
                isUsableImage: Self.isUsablePublishedImage
            )
            sourceURL = source.url
            kind = source.kind
        case .image:
            guard let entryURL = project.entryURL else { throw PublisherError.missingSource }
            sourceURL = entryURL
            kind = "image"
        case .scene:
            if let cachedFallbackURL = Self.cachedSceneFallbackURL(
                entryID: entryID,
                in: entryDirectory
            ) {
                sourceURL = cachedFallbackURL
            } else {
                guard let representativeImageURL else { throw PublisherError.missingSource }
                sourceURL = representativeImageURL
            }
            kind = "scene"
        case .web:
            guard let representativeImageURL else { throw PublisherError.missingSource }
            sourceURL = representativeImageURL
            kind = "image"
        case .application, .unknown:
            throw PublisherError.missingSource
        }
        try validateRegularFile(sourceURL)
        let sourceFingerprint = try Self.sourceFingerprint(for: sourceURL)
        let presentation = presentation.map {
            Self.compositorPresentation($0, kind: kind, framedScenePixels: Self.requiresFramedScenePixels)
        }

        if var reusable = Self.reusablePublication(
            entryID: entryID,
            sourceFingerprint: sourceFingerprint,
            kind: kind,
            in: entryDirectory
        ) {
            // Restarting or rebuilding Keira must not replace an unchanged
            // full-size movie with a fresh immutable generation. Keep the
            // verified media URL and update only lightweight catalog state.
            reusable.metadata.name = project.title
            reusable.metadata.scaling = scaling.rawValue
            reusable.metadata.applyPresentation(presentation)
            reusable.metadata.sourceFingerprint = sourceFingerprint
            reusable.metadata.fallbackFilename = try Self.publishFullQualityFallback(
                kind: kind,
                primaryMediaURL: reusable.sourceURL,
                representativeImageURL: representativeImageURL,
                in: entryDirectory
            ) ?? reusable.metadata.fallbackFilename
            try requireCurrentPublication(revision)
            try Self.writePublicationFile(
                JSONEncoder().encode(reusable.metadata),
                to: entryDirectory.appendingPathComponent("metadata.json"),
                in: entryDirectory
            )
            let activation = try await activatePublishedEntry(
                entryID: entryID,
                filename: reusable.sourceURL.lastPathComponent,
                publicationRevision: revision
            )
            Self.removeManagedSourcesExceedingRetention(
                in: entryDirectory,
                keeping: reusable.sourceURL,
                additionalProtectedURL: nil,
                maximumRetainedCount: activation == .live ? 1 : 2
            )
            return PublicationResult(entryID: entryID, activation: activation)
        }

        let destinationURL = Self.managedSourceDestinationURL(
            for: sourceURL,
            in: entryDirectory
        )
        try requireCurrentPublication(revision)
        let rollbackState = try Self.capturePublicationRollbackState(
            entryID: entryID,
            in: entryDirectory,
            activeSelectionURL: Self.activeSelectionURL
        )
        try installPublicationTransaction(
            revision: revision,
            entryDirectory: entryDirectory,
            destinationURL: destinationURL,
            rollbackState: rollbackState
        )

        do {
            try Self.replaceManagedSource(
                in: entryDirectory,
                with: sourceURL,
                destinationURL: destinationURL
            )

            let media = try await probeMedia(at: destinationURL, kind: kind)
            try requireCurrentPublication(revision)
            let fallbackFilename = try Self.publishFullQualityFallback(
                kind: kind,
                primaryMediaURL: destinationURL,
                representativeImageURL: representativeImageURL,
                in: entryDirectory
            )
            var metadata = EntryMetadata(
                id: entryID,
                name: project.title,
                filename: destinationURL.lastPathComponent,
                kind: kind,
                duration: media.duration,
                fps: media.fps,
                resolution: media.resolution,
                dateAdded: Date(),
                scaling: scaling.rawValue,
                fallbackFilename: fallbackFilename,
                sourceFingerprint: sourceFingerprint
            )
            metadata.applyPresentation(presentation)
            try markCatalogMutationStarted(for: revision)
            try await createThumbnail(
                sourceURL: destinationURL,
                kind: kind,
                fallbackImageURLs: [representativeImageURL, project.previewURL].compactMap { $0 },
                in: entryDirectory,
                publicationRevision: revision
            )
            try requireCurrentPublication(revision)
            try Self.writePublicationFile(
                JSONEncoder().encode(metadata),
                to: entryDirectory.appendingPathComponent("metadata.json"),
                in: entryDirectory
            )
            try Task.checkCancellation()
            try markSelectionMutationStarted(for: revision)
            let activation = try await activatePublishedEntry(
                entryID: entryID,
                filename: destinationURL.lastPathComponent,
                publicationRevision: revision
            )

            // The old immutable source remains the rollback target until every
            // live desktop has acknowledged the exact new filename. When a
            // persisted selection is temporarily dormant, keep that source so
            // WallpaperAgent can reacquire the record it already owns after a
            // restart without a broken-file interval.
            try finishPublication(revision)
            if project.kind == .scene, activation == .live {
                Self.removeSupersededSceneFallbackSources(
                    in: entryDirectory,
                    keeping: destinationURL
                )
            } else {
                Self.removeManagedSourcesExceedingRetention(
                    in: entryDirectory,
                    keeping: destinationURL,
                    additionalProtectedURL: activation == .live
                        ? nil
                        : rollbackState.previousSourceURL,
                    maximumRetainedCount: activation == .live ? 1 : 2
                )
            }
            return PublicationResult(entryID: entryID, activation: activation)
        } catch {
            if !rollbackActivePublication(ifOwnedBy: revision) {
                // A newer publication already restored this transaction before
                // taking ownership. A stale continuation may only clean up the
                // unique source generation it created; it must never touch the
                // catalog or global selection now owned by the newer request.
                Self.removeUncommittedManagedSource(
                    destinationURL,
                    from: entryDirectory
                )
            }
            throw error
        }
    }

    /// Commits the lightweight selection and wakes an already-hosted provider.
    /// Registration remains after both catalog and selection are durable so
    /// System Settings can never cache a newly registered empty provider.
    private func activatePublishedEntry(
        entryID: String,
        filename: String,
        publicationRevision: UInt64
    ) async throws -> PublicationResult.Activation {
        try writeActiveSelection(entryID: entryID)
        try await registerBundledExtension()
        try requireCurrentPublication(publicationRevision)
        notifyLibraryChanged()
        notifySelectionChanged()

        // A running provider switches in place. During boot/login and a
        // WallpaperAgent restart, the durable system selection can outlive its
        // extension process. Treat that state as already configured; asking
        // for another tile selection cannot improve it and creates a recurring
        // false setup prompt after updates and restarts.
        if Self.hasAnyLiveDesktopHost {
            try await waitUntilLiveHost(forEntryID: entryID, filename: filename)
            try requireCurrentPublication(publicationRevision)
            return .live
        }
        return Self.activationWithoutLiveHost(in: Self.currentWallpaperStore())
    }

    nonisolated static func activationWithoutLiveHost(
        in store: Any?
    ) -> PublicationResult.Activation {
        guard let store else { return .unconfirmed }
        let choices = currentOrRootDesktopChoices(store) + currentOrRootChoices(store, contentKey: "Idle")
        let providers = choices.compactMap { $0["Provider"] as? String }.filter { !$0.isEmpty }
        guard !providers.isEmpty else { return .unconfirmed }
        return providers.contains(extensionBundleIdentifier) ? .selected : .activationRequired
    }

    /// Reinstall when needed, then force-register the stable provider after an
    /// explicit repair request. Catalog bytes and the active selection are
    /// already committed before registration is attempted by publish().
    func repairBundledExtensionRegistration() async throws {
        guard #available(macOS 26, *) else { throw PublisherError.unavailable }
        hasRegisteredBundledExtension = false
        try await registerBundledExtension(force: true)
        notifyLibraryChanged()
        notifySelectionChanged()
    }

    /// The updater already registered the replacement. Re-registering a
    /// canonical path can disconnect a host which is still starting. Refresh
    /// any listening context in place. A later launch reads the same catalog.
    func refreshAfterProviderUpdate(markerURL: URL) throws {
        try Self.consumeProviderUpdateMarker(at: markerURL) {
            guard !Self.hasAnyLiveDesktopHost,
                  Self.activationWithoutLiveHost(in: Self.currentWallpaperStore()) == .selected
            else { return }
            Self.logger.info("Preserving selected wallpaper while waiting for WallpaperAgent")
            notifyLibraryChanged()
            notifySelectionChanged()
        }
    }

    nonisolated static func consumeProviderUpdateMarker(
        at url: URL,
        refresh: () -> Void
    ) throws {
        try Task.checkCancellation()
        guard try fileNodeKind(at: url) == .regularFile else { return }
        refresh()
        try FileManager.default.removeItem(at: url)
    }

    /// Startup and ordinary publications must not force-register a healthy
    /// provider. Even registering the same path makes WallpaperAgent publish a
    /// remove/add transition and can disconnect an active desktop context.
    func ensureBundledExtensionRegistration() async throws {
        guard #available(macOS 26, *) else { throw PublisherError.unavailable }
        // Wait for the first publication before installing a new provider.
        // Otherwise Wallpaper Settings can cache an empty catalog at startup.
        guard Self.embeddedExtensionHasExpectedIdentity(in: Self.containingAppURL) else { return }
        try await registerBundledExtension()
    }

    /// Reconciles every publisher-owned entry independently of provider
    /// liveness. `library.json` is an extension cache, while per-entry metadata
    /// is the durable catalog pointer, so dormant entries can safely retain the
    /// named generation plus one rollback without waiting for WallpaperAgent.
    func reconcileManagedPublicationStorage() {
        let reconciled = Self.reconcileManagedPublicationStorage(
            in: Self.extensionVideosURL
        )
        if reconciled > 0 {
            Self.logger.info("Reconciled immutable media retention for \(reconciled) native catalog entries")
        }
    }

    /// Repair is complete only after WallpaperAgent actually launches the
    /// provider to request its Settings catalog. A successful pluginkit exit
    /// alone merely proves that Launch Services accepted a record.
    func waitUntilProviderIsDiscoverable() async throws {
        let attemptCount = max(
            1,
            Self.providerDiscoveryTimeoutMilliseconds
                / Self.sceneHostReadinessPollIntervalMilliseconds
                + 1
        )
        for attempt in 0..<attemptCount {
            try Task.checkCancellation()
            if Self.providerProcessIsRunning {
                return
            }
            if attempt + 1 < attemptCount {
                try await Task.sleep(
                    for: .milliseconds(Self.sceneHostReadinessPollIntervalMilliseconds)
                )
            }
        }
        throw PublisherError.providerDiscoveryTimedOut
    }

    /// Updates compositor-only metadata and asks the already-hosted extension
    /// surfaces to adopt it. This does not replace the media or Scene provider.
    func updatePresentation(
        projectID: String,
        presentation: WallpaperPresentation
    ) throws {
        guard #available(macOS 26, *) else { throw PublisherError.unavailable }
        let entryID = Self.entryID(for: projectID)
        let entryDirectory = Self.entryDirectory(for: entryID)
        _ = try Self.validatedManagedDirectory(entryDirectory)
        let metadataURL = entryDirectory.appendingPathComponent("metadata.json")
        var metadata = try JSONDecoder().decode(
            EntryMetadata.self,
            from: Data(contentsOf: metadataURL)
        )
        guard metadata.id == entryID else { throw PublisherError.unsafeSource }
        let original = metadata
        let presentation = Self.compositorPresentation(
            presentation, kind: metadata.kind, framedScenePixels: Self.requiresFramedScenePixels
        )
        metadata.scaling = presentation.scaling.rawValue
        metadata.applyPresentation(presentation)
        guard metadata != original else { return }
        try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        // Selection handling reloads just this entry. Catalog rescans per
        // slider sample would compete with the live compositor.
        notifySelectionChanged()
    }

    /// Captures the provider's final, display-scaled IOSurface after a native
    /// Scene handoff succeeds. Workshop previews are commonly square and are a
    /// poor Lock Screen fallback; this frame is the exact raster Keira most
    /// recently presented and remains available across app/extension restarts.
    func persistLiveSceneFallback(projectID: String) throws -> URL {
        guard #available(macOS 26, *) else { throw PublisherError.unavailable }
        let entryID = Self.entryID(for: projectID)
        let directory = Self.entryDirectory(for: entryID)
        _ = try Self.validatedManagedDirectory(directory)
        let requestURL = directory.appendingPathComponent("scene-request.json")
        let sessionURL = directory.appendingPathComponent("scene-session.json")
        let request = try JSONDecoder().decode(
            SceneRequest.self,
            from: Data(contentsOf: requestURL, options: [.mappedIfSafe])
        )
        let session = try JSONDecoder().decode(
            SceneSessionDescriptor.self,
            from: Data(contentsOf: sessionURL, options: [.mappedIfSafe])
        )
        guard request.schemaVersion == 1,
              request.projectID == projectID,
              session.schemaVersion == 1,
              session.sessionToken == request.sessionToken,
              session.providerPID > 1,
              Self.processExists(session.providerPID),
              let surfaceID = session.surfaceID,
              surfaceID != 0,
              let surface = IOSurfaceLookup(surfaceID),
              let image = Self.copyImage(from: surface)
        else {
            throw PublisherError.missingSource
        }

        let fallbackURL = try Self.persistSceneFallbackImage(
            image,
            entryID: entryID,
            directory: directory
        )
        notifyLibraryChanged()
        notifySelectionChanged()
        // Keep the prior immutable generation until the next full publication
        // receives an exact hosted-media acknowledgement. Darwin notification
        // delivery is asynchronous, so deleting it here would remove the live
        // extension's rollback target before adoption is proven.
        return fallbackURL
    }

    /// Commits the bundled renderer's GPU-completed first frame as the durable
    /// Scene fallback even when macOS has not activated Keira's native provider
    /// yet. This closes the first-activation gap where a tiny Workshop preview
    /// otherwise remained the desktop, catalog, and Lock Screen still forever.
    func persistRenderedSceneFallback(
        projectID: String,
        imageURL: URL
    ) throws -> URL {
        guard #available(macOS 26, *) else { throw PublisherError.unavailable }
        try validateRegularFile(imageURL)
        let values = try imageURL.resourceValues(forKeys: [.fileSizeKey])
        guard let byteCount = values.fileSize,
              byteCount > 0,
              byteCount <= 128 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithURL(imageURL as CFURL, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                  as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0,
              height.intValue > 0,
              width.intValue <= 16_384,
              height.intValue <= 16_384,
              Int64(width.intValue) * Int64(height.intValue) <= 67_108_864,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary)
        else { throw PublisherError.missingSource }

        let entryID = Self.entryID(for: projectID)
        let directory = Self.entryDirectory(for: entryID)
        _ = try Self.validatedManagedDirectory(directory)
        let fallbackURL = try Self.persistSceneFallbackImage(
            image,
            entryID: entryID,
            directory: directory
        )
        notifyLibraryChanged()
        notifySelectionChanged()
        // Exact-ack cleanup is performed by the next full publication. Retain
        // the prior source here because notification delivery is asynchronous.
        return fallbackURL
    }

    nonisolated static func persistSceneFallbackImage(
        _ image: CGImage,
        entryID: String,
        directory: URL,
        allowedRoot: URL = extensionVideosURL,
        generationID: UUID = UUID(),
        beforeMetadataCommit: () throws -> Void = {}
    ) throws -> URL {
        let directoryURL = try validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        )
        guard image.width > 0,
              image.height > 0,
              image.width <= 16_384,
              image.height <= 16_384,
              Int64(image.width) * Int64(image.height) <= 67_108_864
        else { throw PublisherError.missingSource }

        let metadataURL = directoryURL.appendingPathComponent("metadata.json")
        guard let originalMetadataData = try boundedRegularFileData(
            at: metadataURL,
            maximumByteCount: 1 * 1_024 * 1_024
        ) else { throw PublisherError.missingSource }
        var metadata = try JSONDecoder().decode(
            EntryMetadata.self,
            from: originalMetadataData
        )
        guard metadata.id == entryID, metadata.kind == "scene" else {
            throw PublisherError.unsafeSource
        }

        let thumbnailURL = directoryURL.appendingPathComponent("thumbnail.jpg")
        let originalThumbnailData = try boundedRegularFileData(
            at: thumbnailURL,
            maximumByteCount: 32 * 1_024 * 1_024
        )
        let previousSourceURL: URL? = if isSafeManagedFilename(metadata.filename) {
            directoryURL.appendingPathComponent(
                metadata.filename,
                isDirectory: false
            ).standardizedFileURL
        } else {
            nil
        }
        let rollbackState = PublicationRollbackState(
            metadataData: originalMetadataData,
            thumbnailData: originalThumbnailData,
            activeSelectionData: nil,
            previousSourceURL: previousSourceURL
        )
        let fallbackURL = managedSourceDestinationURL(
            for: URL(fileURLWithPath: "scene-frame.jpg"),
            in: directoryURL,
            generationID: generationID
        )
        metadata.filename = fallbackURL.lastPathComponent
        metadata.resolution = CGSize(width: image.width, height: image.height)

        do {
            // Publish complete pixels at a never-before-used URL before moving
            // either catalog pointer. ImageIO and AVFoundation may cache by URL,
            // so replacing bytes at `last-frame.jpg` is not a generation switch.
            try writeJPEG(image, to: fallbackURL)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fallbackURL.path
            )
            // The thumbnail is part of catalog visibility. Commit it before the
            // metadata pointer, then restore both exact prior files if the final
            // pointer write fails.
            try createThumbnailFromImage(image, in: directoryURL)
            try beforeMetadataCommit()
            try writePublicationFile(
                JSONEncoder().encode(metadata),
                to: metadataURL,
                in: directoryURL,
                allowedRoot: allowedRoot
            )
            return fallbackURL
        } catch {
            let restored = restorePublicationRollbackState(
                rollbackState,
                in: directoryURL,
                activeSelectionURL: directoryURL.appendingPathComponent(
                    ".unused-scene-selection"
                ),
                restoreCatalog: true,
                restoreSelection: false,
                allowedRoot: allowedRoot
            )
            if restored {
                removeUncommittedManagedSource(
                    fallbackURL,
                    from: directoryURL,
                    allowedRoot: allowedRoot
                )
                throw error
            }
            // If rollback itself failed, retain every generation. Deleting the
            // new source could strand metadata whose final atomic write won.
            throw PublisherError.unsafeSource
        }
    }

    /// Publishes independent desktop and Lock Screen motion ceilings to the
    /// extension without replacing its active media entry. Unknown preference
    /// keys are preserved so this app-owned update can coexist with extension
    /// lifecycle and per-display state.
    func updateMotionPreferences(
        desktopAllowsMotion: Bool,
        lockScreenAllowsMotion: Bool,
        pauseWhenOccluded: Bool? = nil,
        desktopOccluded: Bool? = nil
    ) throws {
        guard #available(macOS 26, *) else { return }
        try prepareDirectory(Self.extensionDocumentsURL)
        let preferencesURL = Self.extensionDocumentsURL
            .appendingPathComponent("keira-prefs.json", isDirectory: false)
        var preferences: [String: Any] = [:]
        if let data = try? Data(contentsOf: preferencesURL),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            preferences = existing
        }
        preferences["userPaused"] = preferences["userPaused"] as? Bool ?? false
        preferences["pauseWhenOccluded"] = pauseWhenOccluded
            ?? preferences["pauseWhenOccluded"] as? Bool
            ?? false
        preferences["desktopOccluded"] = desktopOccluded
            ?? preferences["desktopOccluded"] as? Bool
            ?? false
        preferences["alwaysPauseDesktop"] = !desktopAllowsMotion
        preferences["alwaysPauseLockScreen"] = !lockScreenAllowsMotion

        let data = try JSONSerialization.data(
            withJSONObject: preferences,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: preferencesURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: preferencesURL.path
        )
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.preferencesChangedNotification as CFString),
            nil,
            nil,
            true
        )
    }

    /// Creates the capability files before the Scene provider launches. The provider
    /// receives the returned path/token in its environment and writes the live
    /// remote-CAContext descriptor only after its first complete frame.
    nonisolated static func prepareSceneSession(
        projectID: String, displayIdentifier: String? = nil
    ) throws -> SceneSession {
        let suffix: String
        if let displayIdentifier {
            guard let uuid = UUID(uuidString: displayIdentifier) else { throw PublisherError.unavailable }
            suffix = "-" + uuid.uuidString
        } else {
            suffix = ""
        }
        guard #available(macOS 26, *) else {
            throw PublisherError.unavailable
        }
        let entryID = entryID(for: projectID)
        let directory = entryDirectory(for: entryID)
        try prepareManagedEntryDirectory(directory)
        let token = UUID().uuidString + UUID().uuidString
        let request = SceneRequest(schemaVersion: 1, sessionToken: token, projectID: projectID)
        try JSONEncoder().encode(request).write(
            to: directory.appendingPathComponent("scene-request\(suffix).json"),
            options: .atomic
        )
        _ = unlink(directory.appendingPathComponent("scene-session\(suffix).json").path)
        return SceneSession(
            entryID: entryID,
            sessionURL: directory.appendingPathComponent("scene-session\(suffix).json"),
            token: token
        )
    }

    nonisolated static func entryID(for projectID: String) -> String {
        var bytes = Array(SHA256.hash(data: Data(projectID.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )).uuidString
    }

    /// Chooses either the original playable video or a safe still in priority
    /// order. Keeping this transform pure makes unsupported-format behavior
    /// testable without depending on the host's installed media components.
    nonisolated static func videoPublicationSource(
        entryURL: URL?,
        videoIsPlayable: Bool,
        representativeImageURL: URL?,
        previewURL: URL?,
        isUsableImage: (URL) -> Bool
    ) throws -> PublicationSource {
        if videoIsPlayable, let entryURL, entryURL.isFileURL {
            return PublicationSource(url: entryURL, kind: nil)
        }
        for candidate in [representativeImageURL, previewURL].compactMap({ $0 })
        where isUsableImage(candidate) {
            return PublicationSource(url: candidate, kind: "image")
        }
        if entryURL == nil {
            throw PublisherError.missingSource
        }
        throw PublisherError.unplayableVideoWithoutFallback
    }

    /// Identifies unchanged media without hashing hundreds of megabytes on
    /// every launch. This is an idempotency key, not an authenticity check;
    /// regular-file and containment validation remains authoritative.
    nonisolated static func sourceFingerprint(for url: URL) throws -> String {
        guard url.isFileURL else { throw PublisherError.unsafeSource }
        var status = stat()
        let result: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return -1 }
            return Darwin.lstat(path, &status)
        }
        guard result == 0,
              status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              status.st_size > 0 else {
            throw PublisherError.unsafeSource
        }
        let input = [
            url.standardizedFileURL.path,
            String(status.st_size),
            String(status.st_mtimespec.tv_sec),
            String(status.st_mtimespec.tv_nsec),
        ].joined(separator: "|")
        return SHA256.hash(data: Data(input.utf8)).map {
            String(format: "%02x", $0)
        }.joined()
    }

    /// Returns the committed immutable source only when the catalog, media,
    /// thumbnail, and original-source fingerprint all agree. Legacy entries
    /// intentionally miss once so they migrate to fingerprinted metadata.
    nonisolated static func reusablePublication(
        entryID: String,
        sourceFingerprint: String,
        kind: String?,
        in directory: URL,
        allowedRoot: URL = extensionVideosURL
    ) -> ReusablePublication? {
        guard let directoryURL = try? validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        ),
              let metadataData = try? boundedRegularFileData(
                  at: directoryURL.appendingPathComponent("metadata.json"),
                  maximumByteCount: 1 * 1_024 * 1_024
              ),
              let metadata = try? JSONDecoder().decode(
                  EntryMetadata.self,
                  from: metadataData
              ),
              metadata.id == entryID,
              metadata.kind == kind,
              metadata.sourceFingerprint == sourceFingerprint,
              isSafeManagedFilename(metadata.filename),
              metadata.filename.hasPrefix("wallpaper."),
              isUsablePublishedImage(
                  directoryURL.appendingPathComponent("thumbnail.jpg")
              ) else { return nil }
        let sourceURL = directoryURL.appendingPathComponent(
            metadata.filename,
            isDirectory: false
        ).standardizedFileURL
        guard sourceURL.deletingLastPathComponent() == directoryURL,
              (try? fileNodeKind(at: sourceURL)) == .regularFile else { return nil }
        return ReusablePublication(sourceURL: sourceURL, metadata: metadata)
    }

    /// Whether the native wallpaper extension is currently hosting at least one
    /// surface for this exact project. Merely finding the provider in Apple's
    /// persisted wallpaper store is not sufficient: its CAContext may belong to
    /// an extension process that has already crashed.
    nonisolated static func canRouteSceneNatively(projectID: String) -> Bool {
        guard #available(macOS 26, *), isBundledAndSupported else { return false }
        return hasLiveHost(forEntryID: entryID(for: projectID))
    }

    /// A Scene provider can only create its native CAContext session after the
    /// matching extension entry has acquired a live desktop surface. On first
    /// apply the entry does not exist yet, so WallpaperStore stages the preview
    /// and selection before launching the renderer. Existing live entries can
    /// skip that work and switch Scene sessions in place.
    nonisolated static func sceneRequiresPrepublication(
        syncScreenSaver: Bool,
        extensionIsAvailable: Bool,
        exactEntryHasLiveHost: Bool
    ) -> Bool {
        syncScreenSaver && extensionIsAvailable && !exactEntryHasLiveHost
    }

    /// Native Scene attachment is a per-provider-process capability, not a
    /// one-time publication step. Returning the deterministic entry even when
    /// it is already hosted forces each freshly launched renderer to rotate the
    /// session token and replace a stale PID/IOSurface descriptor.
    nonisolated static func sceneSessionEntryID(
        projectID: String,
        syncScreenSaver: Bool,
        extensionIsAvailable: Bool
    ) -> String? {
        guard syncScreenSaver, extensionIsAvailable else { return nil }
        return entryID(for: projectID)
    }

    func waitUntilLiveHost(forEntryID entryID: String, filename: String) async throws {
        let attemptCount = max(
            1,
            Self.sceneHostReadinessTimeoutMilliseconds
                / Self.sceneHostReadinessPollIntervalMilliseconds
                + 1
        )
        try await Self.waitUntilLiveHost(
            forEntryID: entryID,
            attemptCount: attemptCount,
            pollInterval: .milliseconds(Self.sceneHostReadinessPollIntervalMilliseconds),
            hasLiveHost: { candidateEntryID in
                Self.hasLiveHost(
                    forEntryID: candidateEntryID,
                    filename: filename
                )
            }
        )
    }

    /// Deterministic polling seam for first-activation regression tests.
    nonisolated static func waitUntilLiveHost(
        forEntryID entryID: String,
        attemptCount: Int,
        pollInterval: Duration,
        hasLiveHost: @escaping @Sendable (String) -> Bool
    ) async throws {
        for attempt in 0 ..< max(1, attemptCount) {
            try Task.checkCancellation()
            if hasLiveHost(entryID) {
                return
            }
            if attempt + 1 < max(1, attemptCount) {
                try await Task.sleep(for: pollInterval)
            }
        }
        throw PublisherError.sceneHostReadinessTimedOut
    }

    nonisolated static func hasLiveHost(forEntryID entryID: String) -> Bool {
        guard let data = try? Data(contentsOf: nativeHostLivenessURL, options: [.mappedIfSafe])
        else { return false }
        return nativeHostCanPresent(
            entryID: entryID,
            livenessData: data,
            now: Date(),
            processIsCurrentExtension: processIsCurrentExtension
        )
    }

    nonisolated static func hasLiveHost(
        forEntryID entryID: String,
        filename: String
    ) -> Bool {
        guard let data = try? Data(contentsOf: nativeHostLivenessURL, options: [.mappedIfSafe])
        else { return false }
        return nativeHostAcknowledgesMedia(
            entryID: entryID,
            filename: filename,
            livenessData: data,
            now: Date(),
            processIsCurrentExtension: processIsCurrentExtension
        )
    }

    nonisolated static var hasAnyLiveDesktopHost: Bool {
        guard let data = try? Data(contentsOf: nativeHostLivenessURL, options: [.mappedIfSafe])
        else { return false }
        return nativeHostHasAnyDesktopContext(
            livenessData: data,
            now: Date(),
            processIsCurrentExtension: processIsCurrentExtension
        )
    }

    nonisolated static var providerProcessIsRunning: Bool {
        guard let data = try? Data(contentsOf: nativeHostLivenessURL, options: [.mappedIfSafe])
        else { return false }
        return providerProcessIsRunning(
            livenessData: data,
            now: Date(),
            processIsCurrentExtension: processIsCurrentExtension
        )
    }

    /// Catalog discovery legitimately launches with zero wallpaper contexts,
    /// so this check validates only the receipt schema, timestamp, and current
    /// extension process identity—not active playback.
    nonisolated static func providerProcessIsRunning(
        livenessData: Data,
        now: Date,
        processIsCurrentExtension: (Int32) -> Bool
    ) -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let receipt = try? decoder.decode(NativeHostLiveness.self, from: livenessData) {
            return receipt.schemaVersion == 2
                && receipt.extensionPID > 1
                && receipt.updatedAt <= now.addingTimeInterval(5 * 60)
                && processIsCurrentExtension(receipt.extensionPID)
        }
        if let receipt = try? decoder.decode(LegacyNativeHostLiveness.self, from: livenessData) {
            return receipt.schemaVersion == 1
                && receipt.extensionPID > 1
                && receipt.updatedAt <= now.addingTimeInterval(5 * 60)
                && processIsCurrentExtension(receipt.extensionPID)
        }
        return false
    }

    nonisolated static func nativeHostHasAnyDesktopContext(
        livenessData: Data,
        now: Date,
        processIsCurrentExtension: (Int32) -> Bool
    ) -> Bool {
        if validNativeHostReceipt(
            livenessData: livenessData,
            now: now,
            processIsCurrentExtension: processIsCurrentExtension
        ) != nil {
            return true
        }

        // A schema-v1 process cannot prove which contexts are previews or
        // acknowledge the immutable filename. Conservatively treating any
        // current-process context as desktop prevents publication from taking
        // the activationRequired shortcut and deleting its rollback source
        // during an app/extension upgrade. Exact acknowledgement below remains
        // schema-v2-only, so this path can only make publication wait/rollback.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let receipt = try? decoder.decode(
            LegacyNativeHostLiveness.self,
            from: livenessData
        ),
              receipt.schemaVersion == 1,
              receipt.extensionPID > 1,
              receipt.activeContextCount > 0,
              receipt.updatedAt <= now.addingTimeInterval(5 * 60),
              processIsCurrentExtension(receipt.extensionPID)
        else { return false }
        return true
    }

    /// Pure validation seam used by tests. A liveness receipt is trusted only
    /// when it belongs to the currently-running extension process and names the
    /// exact entry held by a non-empty context set. `updatedAt` is not given a
    /// short expiry because a healthy wallpaper can remain unchanged for days;
    /// the process identity is the authoritative freshness check.
    nonisolated static func nativeHostCanPresent(
        entryID: String,
        livenessData: Data,
        now: Date,
        processIsCurrentExtension: (Int32) -> Bool
    ) -> Bool {
        guard let receipt = validNativeHostReceipt(
            livenessData: livenessData,
            now: now,
            processIsCurrentExtension: processIsCurrentExtension
        ) else { return false }
        return receipt.activeNonPreviewEntryIDs.contains(entryID)
    }

    /// A deterministic entry ID proves only that the provider still hosts some
    /// generation of a wallpaper. Publication succeeds only after a non-preview
    /// context acknowledges the exact immutable media filename just committed.
    nonisolated static func nativeHostAcknowledgesMedia(
        entryID: String,
        filename: String,
        livenessData: Data,
        now: Date,
        processIsCurrentExtension: (Int32) -> Bool
    ) -> Bool {
        guard !filename.isEmpty,
              let receipt = validNativeHostReceipt(
                  livenessData: livenessData,
                  now: now,
                  processIsCurrentExtension: processIsCurrentExtension
              )
        else { return false }
        let matchingDesktopContexts = receipt.hostedMedia?.count {
            $0.entryID == entryID
                && $0.filename == filename
                && !$0.isPreview
        } ?? 0
        return matchingDesktopContexts >= receipt.activeDesktopContextCount
    }

    private nonisolated static func validNativeHostReceipt(
        livenessData: Data,
        now: Date,
        processIsCurrentExtension: (Int32) -> Bool
    ) -> NativeHostLiveness? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let receipt = try? decoder.decode(NativeHostLiveness.self, from: livenessData),
              receipt.schemaVersion == 2,
              receipt.extensionPID > 1,
              receipt.activeContextCount > 0,
              receipt.activeDesktopContextCount > 0,
              !receipt.activeNonPreviewEntryIDs.isEmpty,
              receipt.updatedAt <= now.addingTimeInterval(5 * 60),
              processIsCurrentExtension(receipt.extensionPID)
        else { return nil }
        return receipt
    }

    nonisolated static func nativeHostAcknowledgesScene(
        entryID: String,
        sessionToken: String,
        providerPID: Int32
    ) -> Bool {
        guard let data = try? Data(contentsOf: nativeHostLivenessURL, options: [.mappedIfSafe])
        else { return false }
        return nativeHostAcknowledgesScene(
            entryID: entryID,
            sessionToken: sessionToken,
            providerPID: providerPID,
            livenessData: data,
            now: Date(),
            processIsCurrentExtension: processIsCurrentExtension
        )
    }

    nonisolated static func nativeHostAcknowledgesScene(
        entryID: String,
        sessionToken: String,
        providerPID: Int32,
        livenessData: Data,
        now: Date,
        processIsCurrentExtension: (Int32) -> Bool
    ) -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let receipt = try? decoder.decode(NativeHostLiveness.self, from: livenessData),
              nativeHostCanPresent(
                  entryID: entryID,
                  livenessData: livenessData,
                  now: now,
                  processIsCurrentExtension: processIsCurrentExtension
              )
        else { return false }
        return receipt.hostedScenes.contains {
            $0.entryID == entryID
                && $0.sessionToken == sessionToken
                && $0.providerPID == providerPID
                && $0.surfaceID != 0
                && !$0.isPreview
        }
    }

    /// The provider writes its session only after its first complete frame.
    /// Wake already-hosted extension surfaces at that point so they replace a
    /// representative still (or the previous provider's IOSurface) in place.
    nonisolated static func notifySceneSessionReady() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(selectionChangedNotification as CFString),
            nil,
            nil,
            true
        )
    }

    nonisolated static var isBundledAndSupported: Bool {
        guard #available(macOS 26, *) else { return false }
        guard Bundle.main.bundleIdentifier == mainAppBundleIdentifier else { return false }
        if let installer = NativeWallpaperProviderInstaller.bundled {
            return FileManager.default.isReadableFile(atPath: installer.archive.path)
        }
        return embeddedExtensionHasExpectedIdentity(in: containingAppURL)
    }

    nonisolated static var containingAppURL: URL {
        KeiraFileSystemPaths.current.applicationSupportRoot
            .appendingPathComponent("KeiraWallpaperProvider.app", isDirectory: true)
    }

    nonisolated static var bundledExtensionURL: URL {
        extensionURL(in: containingAppURL)
    }

    nonisolated static func extensionURL(in containingAppURL: URL) -> URL {
        containingAppURL
            .appendingPathComponent("Contents/Extensions", isDirectory: true)
            .appendingPathComponent("KeiraWallpaperExtension.appex", isDirectory: true)
    }

    nonisolated static func registrationOutput(
        _ output: String,
        containsExtensionAt extensionURL: URL
    ) -> Bool {
        let expectedPath = extensionURL.standardizedFileURL.path
        return registeredExtensionPaths(in: output) == [expectedPath]
    }

    nonisolated static func registeredExtensionPaths(in output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let value = line.trimmingCharacters(in: .whitespaces)
            guard value.hasPrefix("Path = ") else { return nil }
            return URL(
                fileURLWithPath: String(value.dropFirst("Path = ".count))
            ).standardizedFileURL.path
        }
    }

    nonisolated static var isSelected: Bool {
        guard #available(macOS 26, *) else { return false }
        return currentDesktopOwnership == .native
    }

    /// Desktop readiness is independent of the user's Idle provider choice.
    /// macOS may legitimately pair Keira's native Desktop with the public
    /// Keira.saver path, especially while preserving settings across updates.
    nonisolated static var isDesktopReady: Bool {
        guard #available(macOS 26, *), isBundledAndSupported,
              let root = currentWallpaperStore(),
              let entryID = publishedSelectionEntryID(),
              let livenessData = try? Data(
                contentsOf: nativeHostLivenessURL,
                options: [.mappedIfSafe]
              )
        else { return false }
        return desktopIntegrationIsReady(
            storeValue: root,
            publishedSelectionEntryID: entryID,
            livenessData: livenessData,
            now: Date(),
            processIsCurrentExtension: processIsCurrentExtension
        )
    }

    /// Setup is complete only when the user-selected system record contains a
    /// coherent Keira Desktop/Idle pair and the current extension process is
    /// hosting the exact entry named by Keira's active selection. A store write
    /// or stale receipt alone is never treated as activation.
    nonisolated static var isReady: Bool {
        guard #available(macOS 26, *), isBundledAndSupported,
              let root = currentWallpaperStore(),
              let entryID = publishedSelectionEntryID(),
              let livenessData = try? Data(
                contentsOf: nativeHostLivenessURL,
                options: [.mappedIfSafe]
              )
        else { return false }
        return integrationIsReady(
            storeValue: root,
            publishedSelectionEntryID: entryID,
            livenessData: livenessData,
            now: Date(),
            processIsCurrentExtension: processIsCurrentExtension
        )
    }

    nonisolated static func integrationIsReady(
        storeValue: Any,
        publishedSelectionEntryID: String?,
        livenessData: Data?,
        now: Date,
        processIsCurrentExtension: (Int32) -> Bool
    ) -> Bool {
        guard let publishedSelectionEntryID, let livenessData else { return false }
        return containsCoherentCurrentOrRootExtensionProviderPair(storeValue)
            && nativeHostCanPresent(
                entryID: publishedSelectionEntryID,
                livenessData: livenessData,
                now: now,
                processIsCurrentExtension: processIsCurrentExtension
            )
    }

    nonisolated static func desktopIntegrationIsReady(
        storeValue: Any,
        publishedSelectionEntryID: String?,
        livenessData: Data?,
        now: Date,
        processIsCurrentExtension: (Int32) -> Bool
    ) -> Bool {
        guard let publishedSelectionEntryID, let livenessData else { return false }
        return containsCurrentOrRootExtensionProvider(storeValue)
            && nativeHostCanPresent(
                entryID: publishedSelectionEntryID,
                livenessData: livenessData,
                now: now,
                processIsCurrentExtension: processIsCurrentExtension
            )
    }

    nonisolated static var currentDesktopOwnership: DesktopOwnership {
        guard let root = currentWallpaperStore() else { return .unknown }
        return desktopOwnership(in: root, activeDisplayIDs: activeDisplayUUIDs())
    }

    /// Read a single snapshot. A missing receipt says nothing about who owns
    /// the Desktop, and changing providers through NSWorkspace is destructive.
    @MainActor
    static var shouldPreserveAnimatedDesktop: Bool {
        shouldPreserveAnimatedDesktop(
            in: currentWallpaperStore(),
            activeDisplayIDs: activeDisplayUUIDs(),
            hasLiveNativeDesktop: hasAnyLiveDesktopHost
        )
    }

    nonisolated static func shouldPreserveAnimatedDesktop(
        in store: Any?,
        activeDisplayIDs: Set<String>,
        hasLiveNativeDesktop: Bool
    ) -> Bool {
        guard !hasLiveNativeDesktop, let store,
              desktopOwnership(in: store, activeDisplayIDs: activeDisplayIDs) == .nonNative
        else { return true }
        return containsCurrentOrRootAnimatedDesktopProvider(store)
    }

    /// The Lock Screen/Idle choice is stored independently from the Desktop
    /// choice. A public `NSWorkspace` fallback can replace Desktop while leaving
    /// an orphaned Keira Idle record behind, so recovery must inspect both
    /// surfaces instead of treating a safe Desktop as a safe Lock Screen.
    nonisolated static var hasPersistedIdleSelection: Bool {
        guard #available(macOS 26, *), let root = currentWallpaperStore() else {
            return false
        }
        return containsCurrentOrRootIdleExtensionProvider(root)
    }

    nonisolated static func containsCurrentOrRootAnimatedDesktopProvider(
        _ value: Any
    ) -> Bool {
        currentOrRootDesktopChoices(value).contains { choice in
            guard let provider = choice["Provider"] as? String,
                  !provider.isEmpty else { return false }
            return provider != "com.apple.wallpaper.choice.image"
        }
    }

    /// Resolve ownership conservatively. A public NSWorkspace update is safe
    /// only when every active display has an explicitly non-Keira provider.
    /// Missing, conflicting, or drifting display records preserve the native
    /// provider instead of risking an accidental eviction.
    nonisolated static func desktopOwnership(
        in value: Any,
        activeDisplayIDs: Set<String>
    ) -> DesktopOwnership {
        guard let root = value as? [String: Any], !activeDisplayIDs.isEmpty else {
            return .unknown
        }
        let normalizedIDs = Set(activeDisplayIDs.map { $0.uppercased() })
        let rootDisplays = root["Displays"] as? [String: Any] ?? [:]
        let currentSpace = (root["Spaces"] as? [String: Any])?[""] as? [String: Any]
        let spaceDisplays = currentSpace?["Displays"] as? [String: Any] ?? [:]

        func record(in displays: [String: Any], id: String) -> Any? {
            displays.first { $0.key.uppercased() == id }?.value
        }
        func provider(in displayRecord: Any?) -> String? {
            guard let display = displayRecord as? [String: Any],
                  let desktop = display["Desktop"] as? [String: Any],
                  let content = desktop["Content"] as? [String: Any],
                  let choices = content["Choices"] as? [[String: Any]],
                  let provider = choices.first?["Provider"] as? String,
                  !provider.isEmpty
            else { return nil }
            return provider
        }

        // A shared selection may be the only Desktop record on a system
        // configured to use the same wallpaper on every display.
        let sharedProvider = provider(in: root["AllSpacesAndDisplays"])
            ?? provider(in: currentSpace?["Default"])
        var everyDisplayIsResolvedNonNative = true
        for displayID in normalizedIDs {
            let providers = [
                provider(in: record(in: rootDisplays, id: displayID)),
                provider(in: record(in: spaceDisplays, id: displayID)),
            ].compactMap { $0 }
            if providers.contains(extensionBundleIdentifier) {
                return .native
            }
            if providers.isEmpty && sharedProvider == extensionBundleIdentifier {
                return .native
            }
            if providers.isEmpty && sharedProvider == nil {
                everyDisplayIsResolvedNonNative = false
            }
        }
        return everyDisplayIsResolvedNonNative ? .nonNative : .unknown
    }

    nonisolated static func containsActiveExtensionProvider(
        _ value: Any,
        activeDisplayIDs: Set<String>
    ) -> Bool {
        desktopOwnership(in: value, activeDisplayIDs: activeDisplayIDs) == .native
    }

    /// Checks only the store's current/root display records (not historical
    /// named Spaces). This is the safe fallback when NSScreen's UUID has drifted.
    nonisolated static func containsCurrentOrRootExtensionProvider(_ value: Any) -> Bool {
        currentOrRootDesktopChoices(value).contains {
            $0["Provider"] as? String == extensionBundleIdentifier
        }
    }

    nonisolated static func containsCurrentOrRootIdleExtensionProvider(_ value: Any) -> Bool {
        currentOrRootChoices(value, contentKey: "Idle").contains {
            $0["Provider"] as? String == extensionBundleIdentifier
        }
    }

    /// Activation is coherent only when one authoritative current/root record
    /// contains both Keira's Desktop and Idle choices. Flattening across records
    /// can combine unrelated stale choices and falsely claim Lock Screen setup.
    nonisolated static func containsCurrentOrRootExtensionProviderPair(
        _ value: Any,
        entryID: String? = nil
    ) -> Bool {
        currentOrRootSelectionRecords(value).contains { record in
            guard let desktopChoices = choices(in: record, contentKey: "Desktop"),
                  let idleChoices = choices(in: record, contentKey: "Idle")
            else { return false }
            return extensionChoiceExists(in: desktopChoices, entryID: entryID)
                && extensionChoiceExists(in: idleChoices, entryID: entryID)
        }
    }

    nonisolated static func containsCoherentCurrentOrRootExtensionProviderPair(
        _ value: Any
    ) -> Bool {
        containsCurrentOrRootExtensionProviderPair(value)
    }

    private nonisolated static func extensionChoiceExists(
        in choices: [[String: Any]],
        entryID: String?
    ) -> Bool {
        choices.contains { choice in
            guard choice["Provider"] as? String == extensionBundleIdentifier else {
                return false
            }
            guard let entryID else { return true }
            guard let configuration = choice["Configuration"] as? Data,
                  let configuredEntryID = String(data: configuration, encoding: .utf8)
            else { return false }
            return configuredEntryID == entryID
        }
    }

    private nonisolated static func currentOrRootSelectionRecords(
        _ value: Any
    ) -> [[String: Any]] {
        guard let root = value as? [String: Any] else { return [] }
        var records: [[String: Any]] = []

        if let systemDefault = root["SystemDefault"] as? [String: Any] {
            records.append(systemDefault)
        }
        if let allSpacesAndDisplays = root["AllSpacesAndDisplays"] as? [String: Any] {
            records.append(allSpacesAndDisplays)
        }
        if let displays = root["Displays"] as? [String: Any] {
            records.append(contentsOf: displays.values.compactMap { $0 as? [String: Any] })
        }
        if let currentSpace = (root["Spaces"] as? [String: Any])?[""] as? [String: Any] {
            if let defaultRecord = currentSpace["Default"] as? [String: Any] {
                records.append(defaultRecord)
            }
            if let displays = currentSpace["Displays"] as? [String: Any] {
                records.append(contentsOf: displays.values.compactMap { $0 as? [String: Any] })
            }
        }
        return records
    }

    private nonisolated static func choices(
        in record: [String: Any],
        contentKey: String
    ) -> [[String: Any]]? {
        guard let selection = record[contentKey] as? [String: Any],
              let content = selection["Content"] as? [String: Any]
        else { return nil }
        return content["Choices"] as? [[String: Any]]
    }

    nonisolated static func validPublishedSelectionEntryID(
        data: Data,
        availableEntryIDs: Set<String>
    ) -> String? {
        guard let selection = try? JSONDecoder().decode(ActiveSelection.self, from: data),
              selection.schemaVersion == 1,
              UUID(uuidString: selection.entryID) != nil,
              availableEntryIDs.contains(selection.entryID)
        else { return nil }
        return selection.entryID
    }

    private nonisolated static var extensionDocumentsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers", isDirectory: true)
            .appendingPathComponent(extensionBundleIdentifier, isDirectory: true)
            .appendingPathComponent("Data/Documents", isDirectory: true)
    }

    private nonisolated static var extensionVideosURL: URL {
        extensionDocumentsURL.appendingPathComponent("videos", isDirectory: true)
    }

    private nonisolated static var nativeHostLivenessURL: URL {
        extensionDocumentsURL.appendingPathComponent("native-host-liveness.json")
    }

    private nonisolated static var activeSelectionURL: URL {
        extensionDocumentsURL.appendingPathComponent(
            "active-selection.json",
            isDirectory: false
        )
    }

    /// A provider can still be launching before it writes a liveness receipt.
    /// On an incomplete process snapshot, leave the stable bundle untouched.
    private nonisolated static func providerIsInUse() -> Bool {
        if providerProcessIsRunning { return true }
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return true }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let actual = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard actual > 0, actual < pids.count else { return true }
        return pids.prefix(Int(actual)).contains(where: processIsCurrentExtension)
    }

    private nonisolated static func processIsCurrentExtension(_ pid: Int32) -> Bool {
        var executablePath = [CChar](repeating: 0, count: 4_096)
        guard proc_pidpath(pid, &executablePath, UInt32(executablePath.count)) > 0 else {
            return false
        }
        let pathBytes = executablePath.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return isCanonicalExtensionExecutablePath(
            String(decoding: pathBytes, as: UTF8.self)
        )
    }

    nonisolated static func isCanonicalExtensionExecutablePath(
        _ path: String,
        containingAppURL: URL = containingAppURL
    ) -> Bool {
        let expectedPath = extensionURL(in: containingAppURL)
            .appendingPathComponent("Contents/MacOS/KeiraWallpaperExtension")
            .standardizedFileURL.path
        return URL(fileURLWithPath: path).standardizedFileURL.path == expectedPath
    }

    private nonisolated static func currentWallpaperStore() -> Any? {
        let storeURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
        guard let data = try? Data(contentsOf: storeURL) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil)
    }

    private nonisolated static func currentOrRootDesktopChoices(_ value: Any) -> [[String: Any]] {
        currentOrRootChoices(value, contentKey: "Desktop")
    }

    private nonisolated static func currentOrRootChoices(
        _ value: Any,
        contentKey: String
    ) -> [[String: Any]] {
        guard let root = value as? [String: Any] else { return [] }
        var choices: [[String: Any]] = []

        func appendChoices(from displaysValue: Any?) {
            guard let displays = displaysValue as? [String: Any] else { return }
            for displayRecord in displays.values {
                guard let display = displayRecord as? [String: Any],
                      let selection = display[contentKey] as? [String: Any],
                      let content = selection["Content"] as? [String: Any],
                      let displayChoices = content["Choices"] as? [[String: Any]]
                else { continue }
                choices.append(contentsOf: displayChoices)
            }
        }

        appendChoices(from: root["Displays"])
        let currentSpace = (root["Spaces"] as? [String: Any])?[""] as? [String: Any]
        appendChoices(from: currentSpace?["Displays"])
        if let currentDefault = currentSpace?["Default"] as? [String: Any],
           let selection = currentDefault[contentKey] as? [String: Any],
           let content = selection["Content"] as? [String: Any],
           let defaultChoices = content["Choices"] as? [[String: Any]] {
            choices.append(contentsOf: defaultChoices)
        }
        if let all = root["AllSpacesAndDisplays"] as? [String: Any],
           let selection = all[contentKey] as? [String: Any],
           let content = selection["Content"] as? [String: Any],
           let allChoices = content["Choices"] as? [[String: Any]] {
            choices.append(contentsOf: allChoices)
        }
        if let systemDefault = root["SystemDefault"] as? [String: Any],
           let selection = systemDefault[contentKey] as? [String: Any],
           let content = selection["Content"] as? [String: Any],
           let systemChoices = content["Choices"] as? [[String: Any]] {
            choices.append(contentsOf: systemChoices)
        }
        return choices
    }

    private nonisolated static func activeDisplayUUIDs() -> Set<String> {
        Set(NSScreen.screens.compactMap { screen -> String? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
            else { return nil }
            return (CFUUIDCreateString(nil, uuid) as String).uppercased()
        })
    }

    private nonisolated static func publishedSelectionEntryID() -> String? {
        let selectionURL = extensionDocumentsURL.appendingPathComponent("active-selection.json")
        let videosURL = extensionDocumentsURL.appendingPathComponent("videos", isDirectory: true)
        guard let data = try? Data(contentsOf: selectionURL),
              let directories = try? FileManager.default.contentsOfDirectory(
                at: videosURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              )
        else { return nil }
        let availableEntryIDs = Set(directories.compactMap { url -> String? in
            guard let values = try? url.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
            ]),
                  values.isDirectory == true,
                  values.isSymbolicLink != true,
                  FileManager.default.fileExists(
                    atPath: url.appendingPathComponent("metadata.json").path
                  )
            else { return nil }
            return url.lastPathComponent
        })
        return validPublishedSelectionEntryID(data: data, availableEntryIDs: availableEntryIDs)
    }

    private nonisolated static func entryDirectory(for entryID: String) -> URL {
        extensionVideosURL
            .appendingPathComponent(entryID, isDirectory: true)
    }

    private enum FileNodeKind: Equatable {
        case missing
        case directory
        case regularFile
        case symbolicLink
        case other
    }

    private nonisolated static func fileNodeKind(at url: URL) throws -> FileNodeKind {
        guard url.isFileURL else { throw PublisherError.unsafeSource }
        var status = stat()
        var pathWasUnavailable = false
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                pathWasUnavailable = true
                return -1
            }
            return Darwin.lstat(path, &status)
        }
        if result != 0 {
            if pathWasUnavailable { throw PublisherError.unsafeSource }
            let code = errno
            if code == ENOENT { return .missing }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        switch status.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFDIR): return .directory
        case mode_t(S_IFREG): return .regularFile
        case mode_t(S_IFLNK): return .symbolicLink
        default: return .other
        }
    }

    private func prepareDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard try Self.fileNodeKind(at: url) == .directory else {
            throw PublisherError.unsafeSource
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// Creates or validates a deterministic entry as one real directory directly
    /// beneath the real videos root. Both lexical and symlink-resolved containment
    /// are required before any managed file is written.
    nonisolated static func prepareManagedEntryDirectory(
        _ directory: URL,
        allowedRoot: URL = extensionVideosURL,
        fileManager: FileManager = .default
    ) throws {
        let rootURL = allowedRoot.standardizedFileURL
        let directoryURL = directory.standardizedFileURL
        guard rootURL.isFileURL,
              directoryURL.isFileURL,
              directoryURL.deletingLastPathComponent() == rootURL,
              !directoryURL.lastPathComponent.isEmpty,
              directoryURL.lastPathComponent != ".",
              directoryURL.lastPathComponent != ".."
        else { throw PublisherError.unsafeSource }

        try fileManager.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard try fileNodeKind(at: rootURL) == .directory else {
            throw PublisherError.unsafeSource
        }

        switch try fileNodeKind(at: directoryURL) {
        case .missing:
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        case .directory:
            break
        case .regularFile, .symbolicLink, .other:
            throw PublisherError.unsafeSource
        }

        _ = try validatedManagedDirectory(
            directoryURL,
            allowedRoot: rootURL
        )
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directoryURL.path
        )
    }

    /// Returns the lexical entry after proving that neither the videos root nor
    /// entry is a symlink and that their resolved paths retain direct containment.
    private nonisolated static func validatedManagedDirectory(
        _ directory: URL,
        allowedRoot: URL = extensionVideosURL
    ) throws -> URL {
        let rootURL = allowedRoot.standardizedFileURL
        let directoryURL = directory.standardizedFileURL
        guard rootURL.isFileURL,
              directoryURL.isFileURL,
              directoryURL.deletingLastPathComponent() == rootURL,
              try fileNodeKind(at: rootURL) == .directory,
              try fileNodeKind(at: directoryURL) == .directory
        else { throw PublisherError.unsafeSource }

        let resolvedRootURL = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedDirectoryURL = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedDirectoryURL.deletingLastPathComponent() == resolvedRootURL,
              resolvedDirectoryURL.lastPathComponent == directoryURL.lastPathComponent
        else { throw PublisherError.unsafeSource }
        return directoryURL
    }

    private func validateRegularFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard url.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true else {
            throw PublisherError.unsafeSource
        }
    }

    private nonisolated static func isUsableSceneFallback(_ url: URL) -> Bool {
        isUsablePublishedImage(url)
    }

    /// Resolves the Scene still through the committed catalog pointer instead
    /// of assuming a stable filename. This survives app/extension restarts and
    /// also migrates entries whose metadata still names legacy `last-frame.jpg`.
    nonisolated static func cachedSceneFallbackURL(
        entryID: String,
        in directory: URL,
        allowedRoot: URL = extensionVideosURL
    ) -> URL? {
        guard let directoryURL = try? validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        ),
              let metadataData = try? boundedRegularFileData(
                  at: directoryURL.appendingPathComponent("metadata.json"),
                  maximumByteCount: 1 * 1_024 * 1_024
              ),
              let metadata = try? JSONDecoder().decode(
                  EntryMetadata.self,
                  from: metadataData
              ),
              metadata.id == entryID,
              metadata.kind == "scene",
              isSafeManagedFilename(metadata.filename),
              metadata.filename == sceneFallbackFilename
                  || metadata.filename.hasPrefix("wallpaper.")
        else { return nil }

        let candidateURL = directoryURL.appendingPathComponent(
            metadata.filename,
            isDirectory: false
        ).standardizedFileURL
        guard candidateURL.deletingLastPathComponent() == directoryURL,
              isUsableSceneFallback(candidateURL)
        else { return nil }
        return candidateURL
    }

    private nonisolated static func isUsablePublishedImage(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]),
            values.isRegularFile == true,
            values.isSymbolicLink != true,
            let source = CGImageSourceCreateWithURL(url as CFURL, [
                kCGImageSourceShouldCache: false,
            ] as CFDictionary)
        else { return false }
        guard CGImageSourceGetCount(source) > 0 else { return false }

        // A container/header alone is not enough: truncated workshop previews
        // can still produce an ImageIO source and then fail when the extension
        // actually draws them. Decode only a tiny thumbnail here so publication
        // proves the fallback pixels are readable without allocating the full
        // untrusted image at its authored resolution.
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) != nil
    }

    /// Returns the operation result or `nil` at the deadline. The probe and
    /// timer are intentionally unstructured: after the first result, the loser
    /// is canceled best-effort but is never awaited. Parent cancellation wins
    /// the same gate and propagates as `CancellationError`.
    nonisolated static func firstResult<Value: Sendable>(
        before timeout: Duration,
        operation: @escaping @Sendable () async -> Value
    ) async throws -> Value? {
        let gate = FirstResultGate<Value>()
        let value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.installContinuation(continuation)
                let operationTask = Task {
                    let value = await operation()
                    gate.resolve(value)
                }
                let timeoutTask = Task {
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    gate.resolve(nil)
                }
                gate.installTasks([operationTask, timeoutTask])
            }
        } onCancel: {
            gate.cancel()
        }
        // Cancellation can race a successful probe after the continuation has
        // resumed. Preserve normal structured-cancellation semantics at that
        // boundary instead of returning a stale success to the publisher.
        try Task.checkCancellation()
        return value
    }

    /// Launches a Keira-owned child and waits only until its bounded deadline.
    /// Timeout or parent cancellation requests a normal SIGTERM from Foundation;
    /// it never targets WallpaperAgent and never escalates to a forced kill.
    nonisolated static func runChildProcess(
        _ process: Process,
        timeout: Duration
    ) async throws -> Int32? {
        try Task.checkCancellation()
        let waiter = ProcessExitWaiter()
        process.terminationHandler = { child in
            waiter.finish(with: child.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            throw error
        }

        do {
            let status = try await firstResult(before: timeout) {
                await waiter.value()
            }
            if status == nil, process.isRunning {
                process.terminate()
            }
            return status
        } catch {
            if process.isRunning {
                process.terminate()
            }
            throw error
        }
    }

    private nonisolated static func isPlayableVideo(at url: URL) async throws -> Bool {
        try await firstResult(
            before: .milliseconds(videoPlayabilityProbeTimeoutMilliseconds)
        ) {
            let asset = AVURLAsset(url: url)
            do {
                let isPlayable = try await asset.load(.isPlayable)
                let isReadable = try await asset.load(.isReadable)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                return isPlayable && isReadable && !tracks.isEmpty
            } catch {
                return false
            }
        } ?? false
    }

    private nonisolated static func processExists(_ pid: Int32) -> Bool {
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Copies one IOSurface frame into independently-owned image storage so the
    /// provider can continue drawing immediately after this method unlocks it.
    nonisolated static func copyImage(from surface: IOSurface) -> CGImage? {
        let width = surface.width
        let height = surface.height
        let bytesPerRow = surface.bytesPerRow
        guard width > 0, height > 0,
              width <= 16_384, height <= 16_384,
              bytesPerRow >= width * 4,
              bytesPerRow <= 16_384 * 4,
              Int64(bytesPerRow) * Int64(height) <= 512 * 1_024 * 1_024
        else { return nil }

        surface.lock(options: [.readOnly], seed: nil)
        let data = Data(bytes: surface.baseAddress, count: bytesPerRow * height)
        surface.unlock(options: [.readOnly], seed: nil)

        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Starts a latest-request-wins publication generation. If the actor was
    /// re-entered while an older request awaited AVFoundation or WallpaperAgent,
    /// restore that request's last-known-good state before the newer request is
    /// allowed to capture its own rollback baseline.
    func beginPublication() throws -> UInt64 {
        let supersededTransaction = activePublicationTransaction
        activePublicationTransaction = nil
        let revision = publicationRevisions.begin()
        if let supersededTransaction,
           !restoreAndNotify(supersededTransaction) {
            throw PublisherError.unsafeSource
        }
        return revision
    }

    private func requireCurrentPublication(_ revision: UInt64) throws {
        guard publicationRevisions.owns(revision) else { throw CancellationError() }
    }

    func installPublicationTransaction(
        revision: UInt64,
        entryDirectory: URL,
        destinationURL: URL,
        rollbackState: PublicationRollbackState,
        allowedRoot: URL = extensionVideosURL,
        activeSelectionURL: URL = NativeWallpaperExtensionPublisher.activeSelectionURL
    ) throws {
        try requireCurrentPublication(revision)
        guard activePublicationTransaction == nil else {
            throw CancellationError()
        }
        activePublicationTransaction = ActivePublicationTransaction(
            revision: revision,
            entryDirectory: entryDirectory,
            destinationURL: destinationURL,
            allowedRoot: allowedRoot,
            activeSelectionURL: activeSelectionURL,
            rollbackState: rollbackState,
            catalogMutationStarted: false,
            selectionMutationStarted: false
        )
    }

    func markCatalogMutationStarted(for revision: UInt64) throws {
        try requireCurrentPublication(revision)
        guard activePublicationTransaction?.revision == revision else {
            throw CancellationError()
        }
        activePublicationTransaction?.catalogMutationStarted = true
    }

    func markSelectionMutationStarted(for revision: UInt64) throws {
        try requireCurrentPublication(revision)
        guard activePublicationTransaction?.revision == revision else {
            throw CancellationError()
        }
        activePublicationTransaction?.selectionMutationStarted = true
    }

    private func finishPublication(_ revision: UInt64) throws {
        try requireCurrentPublication(revision)
        guard activePublicationTransaction?.revision == revision else {
            throw CancellationError()
        }
        activePublicationTransaction = nil
    }

    @discardableResult
    func rollbackActivePublication(ifOwnedBy revision: UInt64) -> Bool {
        guard publicationRevisions.owns(revision),
              let transaction = activePublicationTransaction,
              transaction.revision == revision
        else { return false }
        activePublicationTransaction = nil
        restoreAndNotify(transaction)
        return true
    }

    @discardableResult
    private func restoreAndNotify(_ transaction: ActivePublicationTransaction) -> Bool {
        let didMutate = transaction.catalogMutationStarted
            || transaction.selectionMutationStarted
        var restored = true
        if didMutate {
            restored = Self.restorePublicationRollbackState(
                transaction.rollbackState,
                in: transaction.entryDirectory,
                activeSelectionURL: transaction.activeSelectionURL,
                restoreCatalog: transaction.catalogMutationStarted,
                restoreSelection: transaction.selectionMutationStarted,
                allowedRoot: transaction.allowedRoot
            )
            // Restore bytes first, then tell every hosted surface to switch back
            // before unlinking the failed immutable generation.
            notifyLibraryChanged()
            notifySelectionChanged()
        }
        if restored {
            Self.removeUncommittedManagedSource(
                transaction.destinationURL,
                from: transaction.entryDirectory,
                allowedRoot: transaction.allowedRoot
            )
        }
        return restored
    }

    nonisolated static func capturePublicationRollbackState(
        entryID: String,
        in directory: URL,
        activeSelectionURL: URL,
        allowedRoot: URL = extensionVideosURL
    ) throws -> PublicationRollbackState {
        let directoryURL = try validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        )
        let metadataURL = directoryURL.appendingPathComponent("metadata.json")
        let thumbnailURL = directoryURL.appendingPathComponent("thumbnail.jpg")

        let candidateThumbnail = try boundedRegularFileData(
            at: thumbnailURL,
            maximumByteCount: 32 * 1_024 * 1_024
        )
        var metadataData: Data?
        var thumbnailData: Data?
        var previousSourceURL: URL?
        if let candidateMetadata = try boundedRegularFileData(
            at: metadataURL,
            maximumByteCount: 1 * 1_024 * 1_024
        ),
           let metadata = try? JSONDecoder().decode(
               EntryMetadata.self,
               from: candidateMetadata
           ),
           metadata.id == entryID,
           isSafeManagedFilename(metadata.filename),
           metadata.filename == Self.sceneFallbackFilename
               || metadata.filename.hasPrefix("wallpaper.") {
            let candidateSourceURL = directoryURL.appendingPathComponent(
                metadata.filename,
                isDirectory: false
            ).standardizedFileURL
            if candidateSourceURL.deletingLastPathComponent() == directoryURL,
               try fileNodeKind(at: candidateSourceURL) == .regularFile {
                metadataData = candidateMetadata
                previousSourceURL = candidateSourceURL
                if let candidateThumbnail,
                   isUsablePublishedImageData(candidateThumbnail) {
                    thumbnailData = candidateThumbnail
                }
            }
        }

        var activeSelectionData: Data?
        if let candidateSelection = try boundedRegularFileData(
            at: activeSelectionURL,
            maximumByteCount: 64 * 1_024
        ),
           let selection = try? JSONDecoder().decode(
               ActiveSelection.self,
               from: candidateSelection
           ),
           selection.schemaVersion == 1,
           UUID(uuidString: selection.entryID) != nil {
            activeSelectionData = candidateSelection
        }

        return PublicationRollbackState(
            metadataData: metadataData,
            thumbnailData: thumbnailData,
            activeSelectionData: activeSelectionData,
            previousSourceURL: previousSourceURL
        )
    }

    /// Restores only the paths the failed transaction could have mutated. The
    /// catalog pointer is written last so WallpaperAgent never observes old
    /// metadata paired with a replacement thumbnail.
    nonisolated static func restorePublicationRollbackState(
        _ state: PublicationRollbackState,
        in directory: URL,
        activeSelectionURL: URL,
        restoreCatalog: Bool,
        restoreSelection: Bool,
        allowedRoot: URL = extensionVideosURL
    ) -> Bool {
        guard let directoryURL = try? validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        ) else { return false }

        var restored = true
        if restoreCatalog {
            let thumbnailURL = directoryURL.appendingPathComponent("thumbnail.jpg")
            let metadataURL = directoryURL.appendingPathComponent("metadata.json")
            restored = restorePublicationFile(
                state.thumbnailData,
                at: thumbnailURL,
                in: directoryURL,
                allowedRoot: allowedRoot
            )
            restored = restorePublicationFile(
                state.metadataData,
                at: metadataURL,
                in: directoryURL,
                allowedRoot: allowedRoot
            ) && restored
        }
        if restoreSelection {
            restored = restoreUnmanagedRegularFile(
                state.activeSelectionData,
                at: activeSelectionURL
            ) && restored
        }
        return restored
    }

    nonisolated static func writePublicationFile(
        _ data: Data,
        to url: URL,
        in directory: URL,
        allowedRoot: URL = extensionVideosURL
    ) throws {
        let directoryURL = try validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        )
        let targetURL = url.standardizedFileURL
        guard targetURL.deletingLastPathComponent() == directoryURL else {
            throw PublisherError.unsafeSource
        }
        switch try fileNodeKind(at: targetURL) {
        case .missing, .regularFile:
            break
        case .directory, .symbolicLink, .other:
            throw PublisherError.unsafeSource
        }
        try data.write(to: targetURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: targetURL.path
        )
    }

    private nonisolated static func restorePublicationFile(
        _ data: Data?,
        at url: URL,
        in directory: URL,
        allowedRoot: URL
    ) -> Bool {
        if let data {
            do {
                try writePublicationFile(
                    data,
                    to: url,
                    in: directory,
                    allowedRoot: allowedRoot
                )
                return true
            } catch {
                return false
            }
        }
        return removeRegularFileIfPresent(url)
    }

    private nonisolated static func restoreUnmanagedRegularFile(
        _ data: Data?,
        at url: URL
    ) -> Bool {
        guard url.isFileURL else { return false }
        switch try? fileNodeKind(at: url) {
        case .missing:
            if let data {
                do {
                    try data.write(to: url, options: .atomic)
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o600],
                        ofItemAtPath: url.path
                    )
                } catch { return false }
            }
            return true
        case .regularFile:
            if let data {
                do {
                    try data.write(to: url, options: .atomic)
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o600],
                        ofItemAtPath: url.path
                    )
                } catch { return false }
            } else {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch { return false }
            }
            return true
        case .directory, .symbolicLink, .other, nil:
            return false
        }
    }

    private nonisolated static func removeRegularFileIfPresent(_ url: URL) -> Bool {
        switch try? fileNodeKind(at: url) {
        case .missing:
            return true
        case .regularFile:
            do {
                try FileManager.default.removeItem(at: url)
                return true
            } catch {
                return false
            }
        case .directory, .symbolicLink, .other, nil:
            return false
        }
    }

    private nonisolated static func isSafeManagedFilename(_ filename: String) -> Bool {
        !filename.isEmpty
            && filename != "."
            && filename != ".."
            && !filename.contains("/")
            && URL(fileURLWithPath: filename).lastPathComponent == filename
    }

    private nonisolated static func isUsablePublishedImageData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              CGImageSourceGetCount(source) > 0
        else { return false }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) != nil
    }

    private nonisolated static func boundedRegularFileData(
        at url: URL,
        maximumByteCount: Int
    ) throws -> Data? {
        guard url.isFileURL, maximumByteCount > 0 else {
            throw PublisherError.unsafeSource
        }
        var openError: Int32 = 0
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else {
                openError = EINVAL
                return -1
            }
            let result = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            if result < 0 { openError = errno }
            return result
        }
        guard descriptor >= 0 else {
            if openError == ENOENT { return nil }
            if openError == ELOOP { throw PublisherError.unsafeSource }
            throw POSIXError(POSIXErrorCode(rawValue: openError) ?? .EIO)
        }
        defer { Darwin.close(descriptor) }

        var status = stat()
        guard Darwin.fstat(descriptor, &status) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw PublisherError.unsafeSource
        }
        guard status.st_size > 0,
              status.st_size <= off_t(maximumByteCount)
        else { return nil }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        var data = Data()
        data.reserveCapacity(min(Int(status.st_size), maximumByteCount))
        while data.count <= maximumByteCount {
            let remainingIncludingOverflowSentinel = maximumByteCount - data.count + 1
            let chunkSize = min(64 * 1_024, remainingIncludingOverflowSentinel)
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }
            data.append(chunk)
            if data.count > maximumByteCount { return nil }
        }
        guard !data.isEmpty else { return nil }
        return data
    }

    nonisolated static func replaceManagedSource(
        in directory: URL,
        with sourceURL: URL,
        destinationURL: URL,
        allowedRoot: URL = extensionVideosURL,
        fileManager: FileManager = .default
    ) throws {
        let directoryURL = try validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        )
        let managedSourceURL = sourceURL.standardizedFileURL
        let managedDestinationURL = destinationURL.standardizedFileURL
        guard try fileNodeKind(at: managedSourceURL) == .regularFile,
              managedDestinationURL.deletingLastPathComponent() == directoryURL
        else {
            throw PublisherError.unsafeSource
        }
        switch try fileNodeKind(at: managedDestinationURL) {
        case .missing, .regularFile:
            break
        case .directory, .symbolicLink, .other:
            throw PublisherError.unsafeSource
        }

        if managedSourceURL == managedDestinationURL {
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: managedDestinationURL.path
            )
            return
        }

        let stagingURL = directoryURL.appendingPathComponent(
            ".wallpaper-\(UUID().uuidString).stage",
            isDirectory: false
        )
        defer { try? fileManager.removeItem(at: stagingURL) }

        // Copy beside the destination, flush the complete staging file, then use
        // POSIX rename for one atomic namespace switch. `rename` replaces an
        // existing destination without first exposing a missing-file window.
        try fileManager.copyItem(at: managedSourceURL, to: stagingURL)
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: stagingURL.path
        )
        let handle = try FileHandle(forWritingTo: stagingURL)
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        // Revalidate after the potentially long copy. In particular, refuse to
        // replace a destination that became a symlink while bytes were staged.
        _ = try validatedManagedDirectory(directoryURL, allowedRoot: allowedRoot)
        switch try fileNodeKind(at: managedDestinationURL) {
        case .missing, .regularFile:
            break
        case .directory, .symbolicLink, .other:
            throw PublisherError.unsafeSource
        }
        let renameResult = stagingURL.withUnsafeFileSystemRepresentation { sourcePath in
            managedDestinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return EINVAL }
                return Darwin.rename(sourcePath, destinationPath)
            }
        }
        guard renameResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Installs an exact, full-quality still beside animated media. This file
    /// is data owned by the selected provider; publishing it does not call
    /// NSWorkspace and therefore cannot evict the animated wallpaper.
    private nonisolated static func publishFullQualityFallback(
        kind: String?,
        primaryMediaURL: URL,
        representativeImageURL: URL?,
        in directory: URL,
        allowedRoot: URL = extensionVideosURL
    ) throws -> String? {
        if kind == "image" {
            guard isUsablePublishedImage(primaryMediaURL) else { return nil }
            return primaryMediaURL.lastPathComponent
        }
        guard let representativeImageURL,
              isUsablePublishedImage(representativeImageURL) else {
            if kind == "scene", isUsablePublishedImage(primaryMediaURL) {
                return primaryMediaURL.lastPathComponent
            }
            return nil
        }

        let rawExtension = representativeImageURL.pathExtension.lowercased()
        let safeExtension = !rawExtension.isEmpty
            && rawExtension.utf8.count <= 16
            && rawExtension.utf8.allSatisfy { byte in
                (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 122)
            }
                ? rawExtension
                : "img"
        let destinationURL = directory.standardizedFileURL.appendingPathComponent(
            "fallback-full.\(safeExtension)",
            isDirectory: false
        )
        if isUsablePublishedImage(destinationURL),
           FileManager.default.contentsEqual(
               atPath: representativeImageURL.standardizedFileURL.path,
               andPath: destinationURL.standardizedFileURL.path
           ) {
            return destinationURL.lastPathComponent
        }
        try replaceManagedSource(
            in: directory,
            with: representativeImageURL,
            destinationURL: destinationURL,
            allowedRoot: allowedRoot
        )
        guard isUsablePublishedImage(destinationURL) else {
            throw PublisherError.missingSource
        }
        return destinationURL.lastPathComponent
    }

    /// Every publication receives an immutable media URL. Besides preserving
    /// the metadata-named last-known-good file until commit, this prevents an
    /// already-hosted AVFoundation renderer from deduplicating changed bytes at
    /// the same path and lets the liveness receipt acknowledge the exact frame
    /// generation that actually reached WallpaperAgent.
    nonisolated static func managedSourceDestinationURL(
        for sourceURL: URL,
        in directory: URL,
        generationID: UUID = UUID()
    ) -> URL {
        let rawExtension = sourceURL.pathExtension.lowercased()
        let safeExtension = !rawExtension.isEmpty
            && rawExtension.utf8.count <= 16
            && rawExtension.utf8.allSatisfy({ byte in
                (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 122)
            })
                ? rawExtension
                : "dat"
        return directory.standardizedFileURL.appendingPathComponent(
            "wallpaper.\(generationID.uuidString).\(safeExtension)",
            isDirectory: false
        )
    }

    nonisolated static func removeUncommittedManagedSource(
        _ sourceURL: URL,
        from directory: URL,
        allowedRoot: URL = extensionVideosURL,
        fileManager: FileManager = .default
    ) {
        guard let directoryURL = try? validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        ) else { return }
        let sourceURL = sourceURL.standardizedFileURL
        guard sourceURL.deletingLastPathComponent() == directoryURL,
              sourceURL.lastPathComponent.hasPrefix("wallpaper."),
              (try? fileNodeKind(at: sourceURL)) == .regularFile else { return }
        // A rollback that could not restore metadata must never unlink the file
        // still named by the catalog. Treat an unreadable catalog conservatively
        // as committed and leave the extra generation for later safe cleanup.
        do {
            if let metadataData = try boundedRegularFileData(
                at: directoryURL.appendingPathComponent("metadata.json"),
                maximumByteCount: 1 * 1_024 * 1_024
            ) {
                guard let metadata = try? JSONDecoder().decode(
                    EntryMetadata.self,
                    from: metadataData
                ), metadata.filename != sourceURL.lastPathComponent else {
                    return
                }
            }
        } catch {
            return
        }
        try? fileManager.removeItem(at: sourceURL)
    }

    /// Removes older extension variants only after metadata names the newly
    /// installed source. Cleanup is best-effort because an obsolete extra file
    /// is safer than turning a successful publication into a broken entry.
    @discardableResult
    nonisolated static func removeSupersededManagedSources(
        in directory: URL,
        keeping destinationURL: URL,
        allowedRoot: URL = extensionVideosURL,
        fileManager: FileManager = .default
    ) -> Bool {
        guard let directoryURL = try? validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        ) else { return false }
        let keptURL = destinationURL.standardizedFileURL
        guard keptURL.deletingLastPathComponent() == directoryURL,
              (try? fileNodeKind(at: keptURL)) == .regularFile,
              let contents = try? fileManager.contentsOfDirectory(
                  at: directoryURL,
                  includingPropertiesForKeys: nil
              )
        else { return false }
        for url in contents where url.lastPathComponent.hasPrefix("wallpaper.")
            && url.standardizedFileURL != keptURL {
            // Never traverse or follow an unexpected node during best-effort
            // cleanup. Symlinks are left in place for a later safe repair.
            guard (try? fileNodeKind(at: url)) == .regularFile else { continue }
            try? fileManager.removeItem(at: url)
        }
        return true
    }

    /// Bounds immutable generations even while WallpaperAgent is dormant. The
    /// current catalog target is always retained; a temporarily selected but
    /// unhosted provider may additionally retain its previous rollback target.
    /// Any remaining slot is filled by the newest safe regular generation, which
    /// lets startup reconciliation compact older builds without needing a live
    /// acknowledgement first.
    @discardableResult
    nonisolated static func removeManagedSourcesExceedingRetention(
        in directory: URL,
        keeping destinationURL: URL,
        additionalProtectedURL: URL?,
        maximumRetainedCount: Int,
        allowedRoot: URL = extensionVideosURL,
        fileManager: FileManager = .default
    ) -> Bool {
        guard let directoryURL = try? validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        ) else { return false }
        let keptURL = destinationURL.standardizedFileURL
        guard keptURL.deletingLastPathComponent() == directoryURL,
              (try? fileNodeKind(at: keptURL)) == .regularFile,
              let contents = try? fileManager.contentsOfDirectory(
                  at: directoryURL,
                  includingPropertiesForKeys: [.contentModificationDateKey]
              )
        else { return false }

        let managedSources = contents.filter {
            $0.lastPathComponent.hasPrefix("wallpaper.")
                && (try? fileNodeKind(at: $0)) == .regularFile
        }
        var protectedPaths = Set([keptURL.path])
        if let additionalProtectedURL = additionalProtectedURL?.standardizedFileURL,
           additionalProtectedURL.deletingLastPathComponent() == directoryURL,
           additionalProtectedURL.lastPathComponent.hasPrefix("wallpaper."),
           (try? fileNodeKind(at: additionalProtectedURL)) == .regularFile {
            protectedPaths.insert(additionalProtectedURL.path)
        }

        let retentionLimit = max(maximumRetainedCount, protectedPaths.count, 1)
        let newestFirst = managedSources.sorted { lhs, rhs in
            let left = try? lhs.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            let right = try? rhs.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            if left == right { return lhs.lastPathComponent > rhs.lastPathComponent }
            return (left ?? .distantPast) > (right ?? .distantPast)
        }
        for source in newestFirst where protectedPaths.count < retentionLimit {
            protectedPaths.insert(source.standardizedFileURL.path)
        }
        for source in managedSources where !protectedPaths.contains(source.standardizedFileURL.path) {
            try? fileManager.removeItem(at: source)
        }
        return true
    }

    /// Applies dormant-generation retention to all valid direct child entries.
    /// Invalid directories, metadata, and symlinks fail closed and are left
    /// untouched for diagnostics rather than traversed or guessed at.
    @discardableResult
    nonisolated static func reconcileManagedPublicationStorage(
        in videosRoot: URL,
        fileManager: FileManager = .default
    ) -> Int {
        let rootURL = videosRoot.standardizedFileURL
        guard (try? fileNodeKind(at: rootURL)) == .directory,
              let entries = try? fileManager.contentsOfDirectory(
                  at: rootURL,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              )
        else { return 0 }

        var reconciledCount = 0
        for entryDirectory in entries {
            guard let directoryURL = try? validatedManagedDirectory(
                entryDirectory,
                allowedRoot: rootURL
            ),
                  let metadataData = try? boundedRegularFileData(
                      at: directoryURL.appendingPathComponent("metadata.json"),
                      maximumByteCount: 1 * 1_024 * 1_024
                  ),
                  let metadata = try? JSONDecoder().decode(
                      EntryMetadata.self,
                      from: metadataData
                  ),
                  metadata.id == directoryURL.lastPathComponent,
                  isSafeManagedFilename(metadata.filename),
                  metadata.filename.hasPrefix("wallpaper.")
            else { continue }
            let currentURL = directoryURL.appendingPathComponent(
                metadata.filename,
                isDirectory: false
            ).standardizedFileURL
            guard currentURL.deletingLastPathComponent() == directoryURL,
                  (try? fileNodeKind(at: currentURL)) == .regularFile else { continue }
            if removeManagedSourcesExceedingRetention(
                in: directoryURL,
                keeping: currentURL,
                additionalProtectedURL: nil,
                maximumRetainedCount: 2,
                allowedRoot: rootURL,
                fileManager: fileManager
            ) {
                reconciledCount += 1
            }
        }
        return reconciledCount
    }

    /// Scene builds before immutable generations used `last-frame.jpg`. Remove
    /// that migration source, along with old `wallpaper.<generation>.*` files,
    /// only after metadata has committed the kept generation.
    @discardableResult
    nonisolated static func removeSupersededSceneFallbackSources(
        in directory: URL,
        keeping destinationURL: URL,
        allowedRoot: URL = extensionVideosURL,
        fileManager: FileManager = .default
    ) -> Bool {
        guard let directoryURL = try? validatedManagedDirectory(
            directory,
            allowedRoot: allowedRoot
        ),
              let metadataData = try? boundedRegularFileData(
                  at: directoryURL.appendingPathComponent("metadata.json"),
                  maximumByteCount: 1 * 1_024 * 1_024
              ),
              let metadata = try? JSONDecoder().decode(
                  EntryMetadata.self,
                  from: metadataData
              ),
              metadata.kind == "scene",
              metadata.filename == destinationURL.lastPathComponent
        else { return false }

        let removedManagedSources = removeSupersededManagedSources(
            in: directoryURL,
            keeping: destinationURL,
            allowedRoot: allowedRoot,
            fileManager: fileManager
        )
        let legacyURL = directoryURL.appendingPathComponent(
            sceneFallbackFilename,
            isDirectory: false
        )
        if legacyURL.standardizedFileURL != destinationURL.standardizedFileURL,
           (try? fileNodeKind(at: legacyURL)) == .regularFile {
            try? fileManager.removeItem(at: legacyURL)
        }
        return removedManagedSources
    }

    private func probeMedia(at url: URL, kind: String?) async throws -> MediaProbe {
        if kind == "image" || kind == "scene" {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber
            else { return .empty }
            return MediaProbe(
                duration: 0,
                fps: 0,
                resolution: CGSize(width: width.doubleValue, height: height.doubleValue)
            )
        }
        return try await Self.firstResult(
            before: .milliseconds(Self.videoPlayabilityProbeTimeoutMilliseconds)
        ) {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration).seconds) ?? 0
            guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
                return MediaProbe(duration: duration, fps: 0, resolution: .zero)
            }
            let fps = Double((try? await track.load(.nominalFrameRate)) ?? 0)
            let size = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let transformed = size.applying(transform)
            return MediaProbe(
                duration: duration,
                fps: fps,
                resolution: CGSize(
                    width: abs(transformed.width),
                    height: abs(transformed.height)
                )
            )
        } ?? .empty
    }

    private func createThumbnail(
        sourceURL: URL,
        kind: String?,
        fallbackImageURLs: [URL],
        in directory: URL,
        publicationRevision: UInt64
    ) async throws {
        var image: CGImage?
        if kind == "image" || kind == "scene" {
            image = CGImageSourceCreateWithURL(sourceURL as CFURL, nil)
                .flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 960,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary) }
        } else {
            let generated: CGImage?? = try await Self.firstResult(
                before: .milliseconds(Self.videoPlayabilityProbeTimeoutMilliseconds)
            ) {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: sourceURL))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 960, height: 960)
                return try? await generator.image(at: .zero).image
            }
            image = generated ?? nil
        }

        // `firstResult` above deliberately suspends without joining a stuck AV
        // operation. An intervening publish owns the catalog now and must not
        // be overwritten by this stale continuation.
        try requireCurrentPublication(publicationRevision)

        if image == nil {
            for fallbackURL in fallbackImageURLs where Self.isUsablePublishedImage(fallbackURL) {
                image = CGImageSourceCreateWithURL(fallbackURL as CFURL, nil)
                    .flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 960,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                    ] as CFDictionary) }
                if image != nil { break }
            }
        }

        guard let image else {
            // Preserve a last-known-good catalog thumbnail if a replacement
            // video's first frame is temporarily undecodable. Without any
            // valid thumbnail WallpaperAgent omits the entry from Settings, so
            // fail publication before committing new metadata instead of
            // reporting a choice the user can never select.
            let existingThumbnailURL = directory.appendingPathComponent("thumbnail.jpg")
            guard Self.isUsablePublishedImage(existingThumbnailURL) else {
                throw PublisherError.missingSource
            }
            return
        }
        try Self.createThumbnailFromImage(image, in: directory)
    }

    private nonisolated static func createThumbnailFromImage(
        _ image: CGImage,
        in directory: URL
    ) throws {
        let maximumDimension: CGFloat = 960
        let sourceSize = CGSize(width: image.width, height: image.height)
        let scale = min(1, maximumDimension / max(sourceSize.width, sourceSize.height))
        let outputWidth = max(1, Int((sourceSize.width * scale).rounded()))
        let outputHeight = max(1, Int((sourceSize.height * scale).rounded()))
        let thumbnail: CGImage
        if outputWidth == image.width, outputHeight == image.height {
            thumbnail = image
        } else {
            guard let context = CGContext(
                data: nil,
                width: outputWidth,
                height: outputHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw PublisherError.missingSource }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
            guard let resized = context.makeImage() else { throw PublisherError.missingSource }
            thumbnail = resized
        }
        try Self.writeJPEG(
            thumbnail,
            to: directory.appendingPathComponent("thumbnail.jpg", isDirectory: false)
        )
    }

    private nonisolated static func writeJPEG(_ image: CGImage, to url: URL) throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { throw PublisherError.missingSource }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.92,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw PublisherError.missingSource
        }
        try (data as Data).write(to: url, options: .atomic)
    }

    private func registerBundledExtension(force: Bool = false) async throws {
        guard !hasRegisteredBundledExtension else { return }
        let appURL = Self.containingAppURL
        var installed = false
        if let installer = NativeWallpaperProviderInstaller.bundled {
            installed = try await installer.installIfNeeded(at: appURL, isRunning: Self.providerIsInUse)
        }
        let extensionURL = Self.extensionURL(in: appURL)
        guard Self.embeddedExtensionHasExpectedIdentity(in: appURL) else {
            throw PublisherError.unavailable
        }
        let registeredPaths = try await bundledExtensionRegistrationPaths()
        if !force, !installed, Self.registrationPaths(
            registeredPaths,
            containOnlyExtensionAt: extensionURL
        ) {
            hasRegisteredBundledExtension = true
            return
        }
        let expectedPath = extensionURL.standardizedFileURL.path
        for obsoletePath in registeredPaths where obsoletePath != expectedPath {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            process.arguments = ["-r", obsoletePath]
            let terminationStatus: Int32?
            do {
                terminationStatus = try await Self.runChildProcess(
                    process,
                    timeout: .milliseconds(Self.childProcessTimeoutMilliseconds)
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw PublisherError.unavailable
            }
            guard terminationStatus == 0 else { throw PublisherError.unavailable }
        }
        let registrations: [(URL, [String])] = [
            (
                URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"),
                ["-f", "-R", "-trusted", appURL.path]
            ),
            (URL(fileURLWithPath: "/usr/bin/pluginkit"), ["-a", extensionURL.path]),
            (
                URL(fileURLWithPath: "/usr/bin/pluginkit"),
                ["-e", "use", "-i", Self.extensionBundleIdentifier]
            ),
        ]
        for (executableURL, arguments) in registrations {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            let terminationStatus: Int32?
            do {
                terminationStatus = try await Self.runChildProcess(
                    process,
                    timeout: .milliseconds(Self.childProcessTimeoutMilliseconds)
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw PublisherError.unavailable
            }
            guard terminationStatus == 0 else { throw PublisherError.unavailable }
        }
        guard try await bundledExtensionRegistrationIsCurrent(extensionURL: extensionURL) else {
            throw PublisherError.unavailable
        }
        hasRegisteredBundledExtension = true
    }

    nonisolated static func embeddedExtensionHasExpectedIdentity(
        in containingAppURL: URL
    ) -> Bool {
        let fileManager = FileManager.default
        let hostPlistURL = containingAppURL.appendingPathComponent("Contents/Info.plist")
        let extensionURL = Self.extensionURL(in: containingAppURL)
        let extensionPlistURL = extensionURL.appendingPathComponent("Contents/Info.plist")
        let hostExecutableURL = containingAppURL.appendingPathComponent(
            "Contents/MacOS/KeiraWallpaperProvider"
        )
        let extensionExecutableURL = extensionURL.appendingPathComponent(
            "Contents/MacOS/KeiraWallpaperExtension"
        )
        guard bundleIdentifier(at: hostPlistURL) == providerHostBundleIdentifier,
              bundleIdentifier(at: extensionPlistURL) == extensionBundleIdentifier,
              fileManager.isExecutableFile(atPath: hostExecutableURL.path),
              fileManager.isExecutableFile(atPath: extensionExecutableURL.path)
        else { return false }

        let keys: [URLResourceKey] = [.isSymbolicLinkKey]
        var enumerationFailed = false
        guard let enumerator = fileManager.enumerator(
            at: extensionURL,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { _, _ in
                enumerationFailed = true
                return false
            }
        ) else { return false }
        for case let itemURL as URL in enumerator {
            if (try? itemURL.resourceValues(forKeys: Set(keys)).isSymbolicLink) == true {
                return false
            }
        }
        return !enumerationFailed
    }

    nonisolated private static func bundleIdentifier(at plistURL: URL) -> String? {
        guard let data = try? Data(contentsOf: plistURL),
              let value = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = value as? [String: Any]
        else { return nil }
        return dictionary["CFBundleIdentifier"] as? String
    }

    private func bundledExtensionRegistrationIsCurrent(extensionURL: URL) async throws -> Bool {
        Self.registrationPaths(
            try await bundledExtensionRegistrationPaths(),
            containOnlyExtensionAt: extensionURL
        )
    }

    nonisolated private static func registrationPaths(
        _ paths: [String],
        containOnlyExtensionAt extensionURL: URL
    ) -> Bool {
        paths == [extensionURL.standardizedFileURL.path]
    }

    private func bundledExtensionRegistrationPaths() async throws -> [String] {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "keira-pluginkit-\(UUID().uuidString).log",
            isDirectory: false
        )
        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
            throw PublisherError.unavailable
        }
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let outputHandle: FileHandle
        do {
            outputHandle = try FileHandle(forWritingTo: outputURL)
        } catch {
            throw PublisherError.unavailable
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = ["-m", "-A", "-D", "-vv", "-i", Self.extensionBundleIdentifier]
        process.standardOutput = outputHandle
        process.standardError = outputHandle

        let terminationStatus: Int32?
        do {
            terminationStatus = try await Self.runChildProcess(
                process,
                timeout: .milliseconds(Self.childProcessTimeoutMilliseconds)
            )
            try outputHandle.close()
        } catch is CancellationError {
            try? outputHandle.close()
            throw CancellationError()
        } catch {
            try? outputHandle.close()
            throw PublisherError.unavailable
        }
        guard terminationStatus == 0,
              let output = try? String(contentsOf: outputURL, encoding: .utf8)
        else { throw PublisherError.unavailable }
        return Self.registeredExtensionPaths(in: output)
    }

    private func notifyLibraryChanged() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.libraryChangedNotification as CFString),
            nil,
            nil,
            true
        )
    }

    private func writeActiveSelection(entryID: String) throws {
        try FileManager.default.createDirectory(
            at: Self.extensionDocumentsURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let selection = ActiveSelection(
            schemaVersion: 1,
            entryID: entryID,
            updatedAt: Date()
        )
        let selectionURL = Self.activeSelectionURL
        switch try Self.fileNodeKind(at: selectionURL) {
        case .missing, .regularFile:
            break
        case .directory, .symbolicLink, .other:
            throw PublisherError.unsafeSource
        }
        try JSONEncoder().encode(selection).write(to: selectionURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: selectionURL.path
        )
    }

    private func notifySelectionChanged() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.selectionChangedNotification as CFString),
            nil,
            nil,
            true
        )
    }

}
