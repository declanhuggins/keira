import CryptoKit
import Foundation
import Testing
@testable import KeiraiOS

struct AppSmokeTests {
    @Test func supportDirectoryPreservesExistingImports() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("keira-support-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(AppPaths.supportDirectory(in: root).lastPathComponent == "Keira")
        let previous = root.appendingPathComponent("KEIRA", isDirectory: true)
        try FileManager.default.createDirectory(at: previous, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: previous.appendingPathComponent("library"))
        let existing = AppPaths.supportDirectory(in: root).appendingPathComponent("library")
        #expect(try Data(contentsOf: existing) == Data("existing".utf8))
    }

    @Test func exportSessionsDoNotDeleteAConcurrentPreparedWallpaper() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("keira-export-sessions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try AppPaths.prepareExportSession(in: root)
        let prepared = first.appendingPathComponent("wallpaper.jpg")
        try Data("prepared".utf8).write(to: prepared)
        _ = try AppPaths.prepareExportSession(in: root)

        #expect(FileManager.default.fileExists(atPath: prepared.path))
    }

    @Test func shortcutFramingMapsToStableExportCrops() {
        #expect(KeiraWallpaperFraming.fill.crop.mode == .fill)
        #expect(KeiraWallpaperFraming.fit.crop.mode == .fit)
    }

    @Test func wallpaperShortcutRequiresSetupAndPreservesExistingNames() throws {
        let suite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(WallpaperShortcutConfiguration.configuredRunURL(defaults: defaults) == nil)
        defaults.set(true, forKey: "wallpaperShortcutConfigured")
        let oldURL = try #require(WallpaperShortcutConfiguration.configuredRunURL(defaults: defaults))
        let oldName = URLComponents(url: oldURL, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
        #expect(oldName == "Set KEIRA Wallpaper")

        defaults.set(true, forKey: WallpaperShortcutConfiguration.configuredDefaultsKey)
        let newURL = try #require(WallpaperShortcutConfiguration.configuredRunURL(defaults: defaults))
        #expect(newURL.absoluteString == "shortcuts://run-shortcut?name=Set%20Keira%20Wallpaper")
    }

    @Test func shortcutHandoffPersistsOnlyAValidatedImage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("keira-shortcut-handoff-\(UUID().uuidString)", isDirectory: true)
        let destination = root.appendingPathComponent("latest-wallpaper.jpg")
        defer { try? FileManager.default.removeItem(at: root) }
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        ))

        try await WallpaperShortcutHandoff.shared.store(png, at: destination)
        let loaded = try await WallpaperShortcutHandoff.shared.load(from: destination)

        #expect(loaded == png)
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func shortcutHandoffRejectsNonImageData() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("keira-shortcut-invalid-\(UUID().uuidString)", isDirectory: true)
        let destination = root.appendingPathComponent("latest-wallpaper.jpg")
        defer { try? FileManager.default.removeItem(at: root) }

        await #expect(throws: WallpaperShortcutHandoff.HandoffError.self) {
            try await WallpaperShortcutHandoff.shared.store(Data("not an image".utf8), at: destination)
        }
    }

    @Test func pairedExperienceKeepsThePrimaryWallpaperTabs() {
        #expect(AppTab.allCases == [.home, .discover, .library, .settings])
    }

    @Test func nearbyPairingPrefersConcreteLANAddressOverHostnameAndLoopback() throws {
        let selected = try BonjourResolvedAddressSelector.select(
            numericHosts: ["127.0.0.1", "100.100.10.20", "10.0.0.103"],
            fallbackHost: "laptop.local.",
            port: 43_196
        )

        #expect(selected.absoluteString == "http://10.0.0.103:43196")
    }

    @MainActor
    @Test func localLibraryDoesNotInventAnActiveWallpaper() throws {
        let defaultsSuite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let model = AppModel(
            credentialStore: CredentialStore(service: "com.keiraengine.keira.ios.tests.\(UUID())"),
            defaults: defaults
        )
        let project = WallpaperProject(
            id: "local",
            directoryURL: URL(fileURLWithPath: "/tmp/local"),
            title: "On This iPhone",
            kind: .image,
            contentRating: .everyone
        )

        model.projects = [project]
        #expect(model.lastPreviewedProject == nil)

        model.play(project)
        #expect(model.lastPreviewedProject?.id == project.id)
    }

    @MainActor
    @Test func concurrentDesktopArtworkRequestsShareOneTransfer() async throws {
        let service = "com.keiraengine.keira.ios.tests.\(UUID())"
        let credentialStore = CredentialStore(service: service)
        let defaultsSuite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer {
            defaults.removePersistentDomain(forName: defaultsSuite)
            try? credentialStore.delete(account: "companion-token")
            ArtworkURLProtocol.handler = nil
        }
        let token = "test-pairing-token-at-least-twenty"
        try credentialStore.save(token, account: "companion-token")
        let artwork = Data("shared artwork".utf8)
        let digest = SHA256.hash(data: artwork).map { String(format: "%02x", $0) }.joined()
        let counter = ArtworkRequestCounter()
        ArtworkURLProtocol.handler = { request in
            counter.increment()
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": String(artwork.count)]
                  ) else { throw URLError(.badServerResponse) }
            return (response, artwork)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ArtworkURLProtocol.self]
        let model = AppModel(
            credentialStore: credentialStore,
            companionSession: URLSession(configuration: configuration),
            defaults: defaults
        )
        model.pairedHost = PairedHost(
            baseURL: try #require(URL(string: "http://127.0.0.1:43196")),
            displayName: "Test Mac"
        )
        let file = CompanionManifestFile(
            path: "preview.jpg",
            sizeBytes: Int64(artwork.count),
            modifiedAtMs: 1,
            sha256: digest,
            downloadPath: "/v1/items/5678/files/preview.jpg"
        )
        let remote = RemoteWallpaper(
            manifestItem: CompanionManifestItem(
                id: "5678",
                title: "Shared Preview",
                type: "image",
                preview: "preview.jpg",
                manifestId: "1",
                timeUpdated: "1",
                fileCount: 1,
                sizeBytes: Int64(artwork.count),
                files: [file]
            ),
            isDownloaded: false
        )

        async let first = model.remoteArtworkData(for: remote)
        async let second = model.remoteArtworkData(for: remote)
        let results = await [first, second]

        #expect(results == [artwork, artwork])
        #expect(counter.value == 1)
        #expect(await model.remoteArtworkData(for: remote) == artwork)
        #expect(counter.value == 1)
    }

    @Test func mobileSupportNeverExecutesApplicationWallpapers() {
        let project = WallpaperProject(
            id: "application",
            directoryURL: URL(fileURLWithPath: "/tmp/application"),
            title: "Unsafe executable",
            kind: .application
        )

        #expect(project.mobilePlaybackSupport == MobilePlaybackSupport.blocked)
    }

    @Test func videoExportsOfferLivePhotoFirst() {
        #expect(WallpaperExportFormat.livePhoto.title == "Live Photo")
        #expect(WallpaperExportFormat.livePhoto.systemImage == "livephoto")
    }

    @Test func downloadedWebProjectsArePreviewOnlyByDefault() {
        let project = WallpaperProject(
            id: "web",
            directoryURL: URL(fileURLWithPath: "/tmp/web"),
            title: "Downloaded Web",
            kind: .web
        )

        #expect(project.mobilePlaybackSupport == .previewOnly)
    }

    @MainActor
    @Test func staleHostRefreshCannotRepopulateAfterForgetAndRepair() async throws {
        let oldHost = PairedHost(
            baseURL: try #require(URL(string: "http://127.0.0.1:43196")),
            displayName: "Old Host"
        )
        let newHost = PairedHost(
            baseURL: try #require(URL(string: "http://127.0.0.2:43196")),
            displayName: "New Host"
        )
        let gate = HostManifestGate(oldHost: oldHost)
        let credentialStore = CredentialStore(service: "com.keiraengine.keira.ios.tests.\(UUID())")
        let defaultsSuite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let model = AppModel(
            credentialStore: credentialStore,
            hostManifestLoader: { host in await gate.fetch(host) },
            defaults: defaults
        )
        model.pairedHost = oldHost

        let staleRefresh = Task { @MainActor in
            await model.refreshHost(showErrors: false)
        }
        await gate.waitUntilOldRequestStarts()

        model.forgetHost()
        model.pairedHost = newHost
        await model.refreshHost(showErrors: false)
        #expect(model.remoteWallpapers.map(\.title) == ["New Wallpaper"])

        await gate.releaseOldRequest()
        await staleRefresh.value
        #expect(model.pairedHost == newHost)
        #expect(model.remoteWallpapers.map(\.title) == ["New Wallpaper"])
        #expect(!model.isRefreshingHost)
    }

    @MainActor
    @Test func hiddenWorkshopItemsStayOutOfVisibleLibrary() throws {
        let defaultsSuite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let model = AppModel(
            credentialStore: CredentialStore(service: "com.keiraengine.keira.ios.tests.\(UUID())"),
            defaults: defaults
        )
        let project = WallpaperProject(
            id: "1234",
            directoryURL: URL(fileURLWithPath: "/tmp/1234"),
            title: "Visible",
            kind: .image,
            contentRating: .everyone
        )
        model.projects = [project]

        model.hideWallpaper(id: project.id)
        #expect(model.filteredProjects.isEmpty)
        #expect(AppPersistence.loadHidden(defaults: defaults) == Set([project.id]))

        model.restoreHiddenWallpapers()
        #expect(model.filteredProjects.map(\.id) == [project.id])
    }

    @MainActor
    @Test func desktopAcquisitionCannotClaimSuccessWithoutAHost() async throws {
        let defaultsSuite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let model = AppModel(
            credentialStore: CredentialStore(service: "com.keiraengine.keira.ios.tests.\(UUID())"),
            defaults: defaults
        )
        let metadata = SteamWorkshopMetadata(
            id: try WorkshopIdentifier(parsing: "5678"),
            title: "Fixture",
            summary: "",
            previewURL: URL(string: "https://images.steamusercontent.com/ugc/example/preview/"),
            consumerAppID: SteamWorkshopClient.wallpaperEngineAppID,
            tags: ["Image", "Everyone"],
            contentRating: .everyone
        )

        await #expect(throws: CompanionClientError.self) {
            try await model.acquire(metadata)
        }
        #expect(model.pendingAcquisitions.isEmpty)
        #expect(model.notice == nil)
    }

    @MainActor
    @Test func externalPairingLinkCannotVerifyOrReplaceCredentialsWithoutConfirmation() async throws {
        let service = "com.keiraengine.keira.ios.tests.\(UUID())"
        let credentialStore = CredentialStore(service: service)
        let defaultsSuite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer {
            defaults.removePersistentDomain(forName: defaultsSuite)
            try? credentialStore.delete(account: "companion-token")
        }
        let existingHost = PairedHost(
            baseURL: try #require(URL(string: "http://192.168.1.4:43196")),
            displayName: "Existing Mac"
        )
        let existingToken = "existing-pairing-token-at-least-twenty"
        AppPersistence.savePairedHost(existingHost, defaults: defaults)
        try credentialStore.save(existingToken, account: "companion-token")
        let verifier = PairingVerifierProbe()
        let model = AppModel(
            credentialStore: credentialStore,
            hostPairingVerifier: { url, token in
                await verifier.verify(url: url, token: token)
            },
            defaults: defaults
        )
        let replacementToken = "replacement-pairing-token-at-least-twenty"
        let url = try #require(URL(
            string: "keira://pair?v=1&url=http%3A%2F%2F192.168.1.8%3A43196&token=\(replacementToken)&name=Studio%20Mac"
        ))

        model.openURL(url)

        let callsBeforeConfirmation = await verifier.callCount
        #expect(model.presentedSheet == .pairHost)
        #expect(model.pendingExternalPairingInvite?.displayName == "Studio Mac")
        #expect(model.pendingWorkshopInput == nil)
        #expect(callsBeforeConfirmation == 0)
        #expect(model.pairedHost == existingHost)
        #expect(AppPersistence.loadPairedHost(defaults: defaults) == existingHost)
        #expect(try credentialStore.read(account: "companion-token") == existingToken)

        // This call represents the PairHostView Verify & Pair button.
        try await model.pairHost(
            address: "http://192.168.1.8:43196",
            token: replacementToken,
            displayName: "Studio Mac"
        )

        let callsAfterConfirmation = await verifier.callCount
        #expect(callsAfterConfirmation == 1)
        #expect(model.pairedHost?.displayName == "Studio Mac")
        #expect(model.pairedHost?.baseURL.absoluteString == "http://192.168.1.8:43196")
        #expect(try credentialStore.read(account: "companion-token") == replacementToken)
    }

    @MainActor
    @Test func failedHostVerificationPersistsNeitherAddressNorToken() async throws {
        let service = "com.keiraengine.keira.ios.tests.\(UUID())"
        let credentialStore = CredentialStore(service: service)
        let defaultsSuite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer {
            defaults.removePersistentDomain(forName: defaultsSuite)
            try? credentialStore.delete(account: "companion-token")
        }
        let model = AppModel(
            credentialStore: credentialStore,
            hostPairingVerifier: { _, _ in throw URLError(.cannotConnectToHost) },
            defaults: defaults
        )

        await #expect(throws: (any Error).self) {
            try await model.pairHost(
                address: "http://192.168.1.8:43196",
                token: "test-pairing-token-at-least-twenty"
            )
        }

        #expect(model.pairedHost == nil)
        #expect(AppPersistence.loadPairedHost(defaults: defaults) == nil)
        #expect(try credentialStore.read(account: "companion-token") == nil)
    }

    @MainActor
    @Test func verifiedHostPersistsAddressAndDeviceOnlyKeychainToken() async throws {
        let service = "com.keiraengine.keira.ios.tests.\(UUID())"
        let credentialStore = CredentialStore(service: service)
        let defaultsSuite = "com.keiraengine.keira.ios.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuite))
        defer {
            defaults.removePersistentDomain(forName: defaultsSuite)
            try? credentialStore.delete(account: "companion-token")
        }
        let model = AppModel(
            credentialStore: credentialStore,
            hostPairingVerifier: { _, _ in
                CompanionManifest(
                    protocolVersion: CompanionClient.protocolVersion,
                    appId: CompanionClient.wallpaperEngineAppID,
                    generatedAt: "2026-08-14T00:00:00Z",
                    items: [],
                    warnings: []
                )
            },
            defaults: defaults
        )
        let token = "test-pairing-token-at-least-twenty"

        try await model.pairHost(
            address: "http://192.168.1.8:43196",
            token: token,
            displayName: "Studio Mac"
        )

        #expect(model.pairedHost?.displayName == "Studio Mac")
        #expect(AppPersistence.loadPairedHost(defaults: defaults) == model.pairedHost)
        #expect(try credentialStore.read(account: "companion-token") == token)
    }
}

private final class ArtworkRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func increment() {
        lock.withLock { count += 1 }
    }
}

private final class ArtworkURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler:
        (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.resourceUnavailable) }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private actor PairingVerifierProbe {
    private(set) var callCount = 0

    func verify(url _: URL, token _: String) -> CompanionManifest {
        callCount += 1
        return CompanionManifest(
            protocolVersion: CompanionClient.protocolVersion,
            appId: CompanionClient.wallpaperEngineAppID,
            generatedAt: "2026-08-14T00:00:00Z",
            items: [],
            warnings: []
        )
    }
}

private actor HostManifestGate {
    private let oldHost: PairedHost
    private var oldRequestStarted = false
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?

    init(oldHost: PairedHost) {
        self.oldHost = oldHost
    }

    func fetch(_ host: PairedHost) async -> CompanionManifest {
        if host == oldHost {
            oldRequestStarted = true
            startContinuation?.resume()
            startContinuation = nil
            await withCheckedContinuation { releaseContinuation = $0 }
            return manifest(id: "100", title: "Old Wallpaper")
        }
        return manifest(id: "200", title: "New Wallpaper")
    }

    func waitUntilOldRequestStarts() async {
        guard !oldRequestStarted else { return }
        await withCheckedContinuation { startContinuation = $0 }
    }

    func releaseOldRequest() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    private func manifest(id: String, title: String) -> CompanionManifest {
        CompanionManifest(
            protocolVersion: CompanionClient.protocolVersion,
            appId: CompanionClient.wallpaperEngineAppID,
            generatedAt: "2026-08-13T00:00:00Z",
            items: [CompanionManifestItem(
                id: id,
                title: title,
                type: "image",
                contentRating: "everyone",
                manifestId: "1",
                timeUpdated: "1",
                fileCount: 0,
                sizeBytes: 0,
                files: []
            )],
            warnings: []
        )
    }
}
