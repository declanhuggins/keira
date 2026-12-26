import AppKit
import KeiraAudioBridge
import OSLog
import WebKit

@MainActor
final class WebWallpaperRenderer: NSObject, WallpaperRenderer {
    typealias RendererFailureHandler = @MainActor (Error) -> Void
    typealias FileLoadHandler = @MainActor (WKWebView, URL, URL) -> Void

    private static let logger = Logger(subsystem: "com.keiraengine.keira", category: "WebWallpaper")
    private static let representativeSnapshotTimeout: Duration = .seconds(3)

    /// `WKWebView.takeSnapshot` normally calls back promptly, but WebKit can lose
    /// the callback while its content process is exiting or wedged. Keep the
    /// continuation and deadline behind a one-shot gate so Apply can fall back to
    /// the last rendered frame instead of remaining in its loading state forever.
    @MainActor
    private final class SnapshotCompletionGate {
        private enum State {
            case pending
            case resolved(NSImage?)
        }

        private var state = State.pending
        private var continuation: CheckedContinuation<NSImage?, Never>?
        private var timeoutTask: Task<Void, Never>?

        func installContinuation(_ continuation: CheckedContinuation<NSImage?, Never>) {
            switch state {
            case .pending:
                self.continuation = continuation
            case let .resolved(image):
                continuation.resume(returning: image)
            }
        }

        func installTimeoutTask(_ task: Task<Void, Never>) {
            switch state {
            case .pending:
                timeoutTask = task
            case .resolved:
                task.cancel()
            }
        }

        func resolve(_ image: NSImage?) {
            guard case .pending = state else { return }
            state = .resolved(image)
            let continuation = continuation
            self.continuation = nil
            timeoutTask?.cancel()
            timeoutTask = nil
            continuation?.resume(returning: image)
        }
    }

    private let containerView: NSView
    private let webView: WKWebView
    private let frozenImageView = NSImageView(frame: .zero)
    private let entryURL: URL
    private let projectDirectoryURL: URL
    private let frameRate: Int
    private let supportsAudioResponse: Bool
    private let systemAudioCaptureEnabled: Bool
    private var mediaIntegrationEnabled: Bool
    private let mediaSnapshot: (@Sendable () async -> WebMediaIntegrationSnapshot)?
    private let providerDefault: String?
    private var session: WebWallpaperSession?
    private var allowsInitialLoad = false
    private var recheckTask: Task<Void, Never>?
    private let sourceEntry: URL
    private let sourceRoot: URL
    private let rendererFailureHandler: RendererFailureHandler?
    private let fileLoadHandler: FileLoadHandler
    private let stagedReadRootURL: URL?
    private let stagedPropertyOverrides: [String: JSONValue]
    private let presetImages: [String: JSONValue]
    private var propertyState: WebWallpaperPropertyState
    private var userProperties: [String: JSONValue]
    private var muted: Bool
    private var volume = 1.0
    private var playbackRate = 1.0
    private var isLoaded = false
    private var isPaused = false
    private var systemAudioTimer: Timer?
    private var hasSystemAudioListener = false
    private var isConsumingSystemAudio = false
    private var hasSystemAudioMonitorLease = false
    private var systemAudioCaptureAvailable = false
    private var mediaIntegrationTask: Task<Void, Never>?
    private var mediaListenerRegistrations = Set<String>()
    private var directoryFilesByProperty: [String: Set<String>] = [:]
    private var initialNavigationDeadlineTask: Task<Void, Never>?
    private var firstPaintTask: Task<Void, Never>?
    private var hasCompletedInitialNavigation = false
    private var hasReportedTerminalFailure = false
    private var isReleased = false

    private static let audioRegistrationHandlerName = "keiraAudioRegistration"
    private static let mediaRegistrationHandlerName = "keiraMediaRegistration"
    private static let fileRequestHandlerName = "keiraFileRequest"

    var view: NSView { containerView }
    var webViewForTesting: WKWebView { webView }
    var projectDirectoryURLForTesting: URL { projectDirectoryURL }
    var userPropertiesForTesting: [String: JSONValue] { userProperties }
    var isShowingFrozenFrame: Bool {
        frozenImageView.image != nil && !frozenImageView.isHidden
    }
    private var isReadyForDisplay: Bool { isLoaded && firstPaintTask == nil }

    init(
        entryURL: URL,
        projectDirectoryURL: URL,
        frameRate: Int,
        muted: Bool,
        userProperties: [String: JSONValue],
        propertyDefinitions: [WallpaperProperty] = [],
        initialViewportSize: CGSize? = nil,
        contentScale: CGFloat? = nil,
        supportsAudioResponse: Bool = false,
        systemAudioCaptureEnabled: Bool = false,
        mediaIntegrationEnabled: Bool = false,
        webAccess: WebWallpaperAccess? = nil,
        serviceClient: WebServiceClient = .shared,
        mediaSnapshot: (@Sendable () async -> WebMediaIntegrationSnapshot)? = nil,
        initialNavigationTimeout: Duration = .seconds(15),
        rendererFailureHandler: RendererFailureHandler? = nil,
        fileLoadHandler: FileLoadHandler? = nil
    ) {
        let filePropertyIDs = Set(propertyDefinitions.compactMap {
            $0.kind == .file || $0.kind == .texture ? $0.id : nil
        })
        let directoryPropertyIDs = Set(propertyDefinitions.compactMap {
            $0.kind == .directory ? $0.id : nil
        })
        let preparedContent = Self.prepareReadRoot(
            entryURL: entryURL,
            projectDirectoryURL: projectDirectoryURL,
            userProperties: userProperties,
            filePropertyIDs: filePropertyIDs,
            directoryPropertyIDs: directoryPropertyIDs
        )
        self.sourceEntry = entryURL
        self.sourceRoot = projectDirectoryURL
        self.entryURL = preparedContent.entryURL
        self.projectDirectoryURL = preparedContent.projectDirectoryURL
        self.stagedReadRootURL = preparedContent.stagedReadRootURL
        self.stagedPropertyOverrides = preparedContent.stagedPropertyOverrides
        self.presetImages = WorkshopPreset.imageOverrides(propertyDefinitions, in: preparedContent.projectDirectoryURL)
        self.propertyState = WebWallpaperPropertyState(
            properties: propertyDefinitions,
            selectableFileIDs: filePropertyIDs.union(directoryPropertyIDs),
            audioProcessingEnabled: supportsAudioResponse ? systemAudioCaptureEnabled : nil
        )
        self.frameRate = frameRate
        self.supportsAudioResponse = supportsAudioResponse
        self.systemAudioCaptureEnabled = systemAudioCaptureEnabled
        self.mediaIntegrationEnabled = mediaIntegrationEnabled
        self.mediaSnapshot = mediaSnapshot
        self.providerDefault = propertyDefinitions.first { $0.id == "provider" }?.value?.stringValue
        self.rendererFailureHandler = rendererFailureHandler
        self.fileLoadHandler = fileLoadHandler ?? { webView, entryURL, projectDirectoryURL in
            webView.loadFileURL(entryURL, allowingReadAccessTo: projectDirectoryURL)
        }
        self.muted = muted
        self.userProperties = preparedContent.userProperties

        // Web wallpapers frequently size a canvas from the initial browser
        // viewport. Starting navigation with a zero-sized WKWebView lets that
        // first frame use broken geometry until AppKit's later layout pass,
        // which can also poison the representative snapshot. Give WebKit the
        // final display-sized viewport before any page code can run.
        let initialFrame = CGRect(origin: .zero, size: initialViewportSize ?? .zero)
        containerView = NSView(frame: initialFrame)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = false

        let networkIsolation = WKUserScript(
            source: Self.networkIsolationScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        )
        configuration.userContentController.addUserScript(networkIsolation)

        let frameRateLimiter = WKUserScript(
            source: Self.frameRateLimiterScript(frameRate: frameRate, contentScale: contentScale),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        )
        configuration.userContentController.addUserScript(frameRateLimiter)

        let bootstrap = WKUserScript(
            source: Self.bootstrapScript + (muted ? "\n;globalThis.__keiraPageAudio?.setMuted(true);" : ""),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        )
        configuration.userContentController.addUserScript(bootstrap)

        webView = WKWebView(frame: initialFrame, configuration: configuration)
        webView.underPageBackgroundColor = .black
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.isInspectable = false
        if let contentScale {
            webView.wantsLayer = true
            webView.layer?.contentsScale = max(0.5, contentScale)
        }

        containerView.wantsLayer = true
        containerView.layer?.backgroundColor = NSColor.black.cgColor
        webView.translatesAutoresizingMaskIntoConstraints = false
        frozenImageView.translatesAutoresizingMaskIntoConstraints = false
        frozenImageView.imageScaling = .scaleAxesIndependently
        // WebKit can paint a white document before the wallpaper's CSS loads.
        // Keep it rendering under the same black backing used for paused frames.
        frozenImageView.wantsLayer = true
        frozenImageView.layer?.backgroundColor = NSColor.black.cgColor
        containerView.addSubview(webView)
        containerView.addSubview(frozenImageView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            webView.topAnchor.constraint(equalTo: containerView.topAnchor),
            webView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            frozenImageView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            frozenImageView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            frozenImageView.topAnchor.constraint(equalTo: containerView.topAnchor),
            frozenImageView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
        ])
        containerView.layoutSubtreeIfNeeded()

        super.init()
        configuration.userContentController.add(
            self,
            contentWorld: .page,
            name: Self.audioRegistrationHandlerName
        )
        configuration.userContentController.add(
            self,
            contentWorld: .page,
            name: Self.mediaRegistrationHandlerName
        )
        configuration.userContentController.add(
            self,
            contentWorld: .page,
            name: Self.fileRequestHandlerName
        )
        webView.navigationDelegate = self
        webView.uiDelegate = self
        armInitialNavigationDeadline(initialNavigationTimeout)
        installNetworkPolicyAndLoad(access: webAccess, client: serviceClient, entry: entryURL, root: projectDirectoryURL)
    }

    func play() {
        guard isPaused, !isReleased else { return }
        isPaused = false
        if isLoaded { session?.start() }
        frozenImageView.image = nil
        frozenImageView.isHidden = isReadyForDisplay
        webView.isHidden = false
        notifyPaused(false)
        updateSystemAudioDelivery()
        updateMediaIntegrationDelivery()
    }

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        session?.stop()
        notifyPaused(true)
        updateSystemAudioDelivery()
        updateMediaIntegrationDelivery()
        freezeCurrentFrame()
    }

    func stopAndRelease() {
        guard !isReleased else { return }
        isReleased = true
        recheckTask?.cancel()
        session?.stop()
        session = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: WebWallpaperSession.name, contentWorld: .page)
        initialNavigationDeadlineTask?.cancel()
        initialNavigationDeadlineTask = nil
        isPaused = true
        stopSystemAudioDelivery()
        notifyPaused(true)
        coverWebContent()
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.audioRegistrationHandlerName,
            contentWorld: .page
        )
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.mediaRegistrationHandlerName,
            contentWorld: .page
        )
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.fileRequestHandlerName,
            contentWorld: .page
        )
        mediaListenerRegistrations.removeAll()
        stopMediaIntegrationDelivery()
        if let stagedReadRootURL {
            try? FileManager.default.removeItem(at: stagedReadRootURL)
        }
    }

    func setMuted(_ muted: Bool) {
        guard muted != self.muted else { return }
        self.muted = muted
        applyRuntimeConfiguration()
    }

    func setVolume(_ volume: Double) {
        let normalized = min(1, max(0, volume))
        guard normalized != self.volume else { return }
        self.volume = normalized
        applyRuntimeConfiguration()
    }

    func setPlaybackRate(_ rate: Double) {
        let normalized = min(2, max(0.25, rate))
        guard normalized != playbackRate else { return }
        playbackRate = normalized
        applyRuntimeConfiguration()
    }

    func handleDesktopPointerEvent(_ event: DesktopPointerEvent) {
        guard isLoaded, !isPaused,
              let payload = Self.desktopPointerEventJSON(event) else { return }
        webView.evaluateJavaScript(
            "globalThis.__keiraDesktopPointer?.dispatch(\(payload));"
        )
    }

    func captureRepresentativeImageData() async -> Data? {
        // Apply returns before navigation finishes. Give the local-only page a
        // bounded opportunity to reach its first complete frame without holding
        // up scrolling or the Apply interaction itself.
        for _ in 0 ..< 50 where !isReadyForDisplay {
            guard !isReleased, !hasReportedTerminalFailure, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard isReadyForDisplay, !Task.isCancelled,
              webView.bounds.width >= 1, webView.bounds.height >= 1 else { return nil }

        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        let backingScale = max(webView.window?.backingScaleFactor ?? 1, 1)
        let nativeWidth = webView.bounds.width * backingScale
        let nativeHeight = webView.bounds.height * backingScale
        // A normal 6K display remains pixel-for-pixel. The ceiling prevents a
        // malicious or broken virtual display geometry from forcing an
        // unbounded WebKit allocation while generating a nonessential fallback.
        let maxPixels: CGFloat = 40_000_000
        let safetyScale = min(1, sqrt(maxPixels / max(1, nativeWidth * nativeHeight)))
        configuration.snapshotWidth = NSNumber(value: Double(nativeWidth * safetyScale))

        let image = await Self.boundedSnapshot(
            before: Self.representativeSnapshotTimeout
        ) { completion in
            webView.takeSnapshot(with: configuration) { image, _ in
                completion(image)
            }
        }
        guard let image,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Testable hard deadline for callback-style WebKit work. Cancellation and
    /// timeout both return `nil`; a callback that arrives afterward is ignored.
    static func boundedSnapshot(
        before timeout: Duration,
        request: (@escaping (NSImage?) -> Void) -> Void
    ) async -> NSImage? {
        let gate = SnapshotCompletionGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.installContinuation(continuation)
                request { [weak gate] image in
                    gate?.resolve(image)
                }
                let timeoutTask = Task { @MainActor in
                    do {
                        try await Task.sleep(for: timeout)
                    } catch {
                        return
                    }
                    gate.resolve(nil)
                }
                gate.installTimeoutTask(timeoutTask)
            }
        } onCancel: {
            Task { @MainActor in
                gate.resolve(nil)
            }
        }
    }

    func applyUserProperties(_ properties: [String: JSONValue]) {
        userProperties = properties
        for (key, staged) in stagedPropertyOverrides {
            guard case let .string(path) = properties[key], !path.isEmpty else {
                userProperties[key] = .string("")
                continue
            }
            userProperties[key] = staged
        }
        guard isLoaded else { return }
        deliverUserProperties()
    }

    private func deliverUserProperties() {
        session?.setProvider(userProperties["provider"]?.stringValue ?? providerDefault)
        synchronizeDirectoryProperties()
        let values = userProperties.merging(presetImages) { selection, image in
            selection == .string("") ? image : selection
        }
        guard let event = propertyState.nextEvent(overrides: values),
              let data = try? JSONEncoder().encode(event),
              let argument = Self.jsonLiteral(String(decoding: data, as: UTF8.self)) else { return }
        webView.evaluateJavaScript(
            "globalThis.__keiraPropertyDelivery?.receive('applyUserProperties', JSON.parse(\(argument)));"
        )
    }

    private func notifyPaused(_ paused: Bool) {
        let literal = paused ? "true" : "false"
        webView.evaluateJavaScript(
            "globalThis.__keiraAnimationFrameController?.setPaused(\(literal));"
        )
        guard isLoaded else { return }
        webView.evaluateJavaScript(
            "try { globalThis.__keiraPropertyDelivery?.receive('setPaused', \(literal)); } " +
            "finally { globalThis.__keiraPageAudio?.setPaused(\(literal)); }"
        )
    }

    private func coverWebContent() {
        firstPaintTask?.cancel()
        firstPaintTask = nil
        isLoaded = false
        frozenImageView.image = nil
        frozenImageView.isHidden = false
        webView.isHidden = false
    }

    private func revealAfterFirstPaint() {
        firstPaintTask?.cancel()
        firstPaintTask = Task { @MainActor [weak self, webView] in
            // didFinish can precede compositing. Wait for pending screen updates
            // without copying the desktop or depending on a running animation loop.
            if webView.bounds.width >= 1, webView.bounds.height >= 1 {
                let configuration = WKSnapshotConfiguration()
                configuration.rect = CGRect(origin: webView.bounds.origin, size: CGSize(width: 1, height: 1))
                configuration.afterScreenUpdates = true
                _ = await Self.boundedSnapshot(before: Self.representativeSnapshotTimeout) { completion in
                    webView.takeSnapshot(with: configuration) { image, _ in completion(image) }
                }
            }
            guard let self, !Task.isCancelled, self.isLoaded else { return }
            self.firstPaintTask = nil
            self.frozenImageView.isHidden = true
            if self.isPaused { self.freezeCurrentFrame() }
        }
    }

    private func freezeCurrentFrame() {
        guard isReadyForDisplay else { return }
        webView.takeSnapshot(with: nil) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self, self.isReadyForDisplay, self.isPaused, let image else { return }
                self.frozenImageView.image = image
                self.frozenImageView.isHidden = false
                self.webView.isHidden = true
            }
        }
    }

    private func applyRuntimeConfiguration() {
        guard isLoaded else { return }
        let mutedLiteral = muted ? "true" : "false"
        webView.evaluateJavaScript(
            "globalThis.__keiraPageAudio?.setMuted(\(mutedLiteral));" +
            "globalThis.__keiraPageAudio?.setVolume(\(volume));" +
            "globalThis.__keiraPageAudio?.setPlaybackRate(\(playbackRate));"
        )
    }

    private func installNetworkPolicyAndLoad(access: WebWallpaperAccess?, client: WebServiceClient, entry: URL, root: URL) {
        let rules = #"""
        [
          {"trigger":{"url-filter":"^https?://.*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?://.*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^ftp://.*"},"action":{"type":"block"}}
        ]
        """#
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "Keira.BlockRemoteWallpaperResources.v1",
            encodedContentRuleList: rules
        ) { [weak self] ruleList, error in
            guard let ruleList else {
                let reason = error?.localizedDescription ?? "the content blocker was unavailable"
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    Self.logger.error("Web wallpaper blocked because network isolation failed: \(reason, privacy: .public)")
                    self.reportTerminalFailure(reason: "offline network isolation failed (\(reason))")
                }
                return
            }
            let transferableRuleList = UncheckedSendableRuleList(value: ruleList)
            Task { @MainActor [weak self, transferableRuleList] in
                guard let self,
                      !self.isReleased,
                      !self.hasReportedTerminalFailure else { return }
                self.webView.configuration.userContentController.add(transferableRuleList.value)
                if let access, let manifest = await Task.detached(priority: .userInitiated, operation: {
                    WebServiceManifest.inspect(entry: entry, root: root)
                }).value {
                    guard !self.isReleased, !self.hasReportedTerminalFailure else { return }
                    self.session = WebWallpaperSession(manifest: manifest, entry: self.entryURL,
                        view: self.webView, access: access, client: client) { [weak self] in
                        self?.refreshAccess()
                    }
                }
                self.reloadLocalPage()
            }
        }
    }

    // A Workshop update may have replaced the HTML since the original apply.
    // Suspend all capabilities synchronously, then re-check before reloading.
    private func refreshAccess() {
        guard !isReleased, !hasReportedTerminalFailure else { return }
        isLoaded = false
        session?.stop()
        stopMediaIntegrationDelivery()
        stopSystemAudioDelivery()
        recheckTask?.cancel()
        let entry = sourceEntry, root = sourceRoot
        recheckTask = Task { [weak self] in
            let current = await Task.detached(priority: .userInitiated) {
                WebServiceManifest.inspect(entry: entry, root: root)
            }.value
            guard let self, !Task.isCancelled, !isReleased, !hasReportedTerminalFailure else { return }
            if session?.manifest != current {
                // A staged read root still contains the previous version. Only
                // a fresh Apply may attach services to a changed project.
                session = nil
                webView.configuration.userContentController.removeScriptMessageHandler(
                    forName: WebWallpaperSession.name, contentWorld: .page)
            }
            recheckTask = nil
            reloadLocalPage()
        }
    }

    private func reloadLocalPage() {
        guard !isReleased, !hasReportedTerminalFailure else { return }
        guard WebServiceManifest.validEntry(entryURL, root: projectDirectoryURL) else {
            reportTerminalFailure(reason: "Invalid local Web entry")
            return
        }
        isLoaded = false
        session?.stop()
        stopMediaIntegrationDelivery()
        allowsInitialLoad = true
        fileLoadHandler(webView, entryURL, projectDirectoryURL)
    }

    func setMediaIntegration(_ enabled: Bool) {
        // Changing the allowed players also invalidates the current page and any pending replies.
        mediaIntegrationEnabled = enabled
        if isLoaded { refreshAccess() }
    }

    private func armInitialNavigationDeadline(_ timeout: Duration) {
        initialNavigationDeadlineTask?.cancel()
        initialNavigationDeadlineTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self,
                  !self.isReleased,
                  !self.hasCompletedInitialNavigation,
                  !self.hasReportedTerminalFailure else { return }
            self.reportTerminalFailure(
                reason: "the initial page did not finish before its readiness deadline"
            )
        }
    }

    private func markInitialNavigationComplete() {
        guard !isReleased, !hasReportedTerminalFailure else { return }
        hasCompletedInitialNavigation = true
        initialNavigationDeadlineTask?.cancel()
        initialNavigationDeadlineTask = nil
    }

    private func reportTerminalFailure(reason: String) {
        guard !isReleased, !hasReportedTerminalFailure else { return }
        hasReportedTerminalFailure = true
        session?.stop()
        initialNavigationDeadlineTask?.cancel()
        initialNavigationDeadlineTask = nil
        coverWebContent()
        stopSystemAudioDelivery()
        stopMediaIntegrationDelivery()
        webView.stopLoading()
        rendererFailureHandler?(
            WallpaperRendererError.webWallpaperFailed(entryURL, reason)
        )
    }

    private func updateSystemAudioDelivery() {
        guard isLoaded, !isPaused, hasSystemAudioListener else {
            stopSystemAudioDelivery()
            return
        }
        if !isConsumingSystemAudio {
            isConsumingSystemAudio = true
            if supportsAudioResponse && systemAudioCaptureEnabled {
                let monitor = KeiraSystemAudioSpectrumMonitor.shared()
                systemAudioCaptureAvailable = monitor.beginConsuming()
                hasSystemAudioMonitorLease = systemAudioCaptureAvailable
                if !systemAudioCaptureAvailable {
                    monitor.endConsuming()
                    let reason = monitor.lastError ?? "Screen & System Audio Recording permission is unavailable"
                    Self.logger.error("System audio response unavailable: \(reason, privacy: .public)")
                }
            }
        }
        webView.evaluateJavaScript(
            "globalThis.__keiraSetNativeAudioAvailable?.(\(systemAudioCaptureAvailable ? "true" : "false"));"
        )

        guard systemAudioCaptureAvailable, systemAudioTimer == nil else { return }

        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.deliverSystemAudioSpectrum()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        systemAudioTimer = timer
        deliverSystemAudioSpectrum()
    }

    private func stopSystemAudioDelivery() {
        systemAudioTimer?.invalidate()
        systemAudioTimer = nil
        guard isConsumingSystemAudio else { return }
        isConsumingSystemAudio = false
        systemAudioCaptureAvailable = false
        if hasSystemAudioMonitorLease {
            hasSystemAudioMonitorLease = false
            KeiraSystemAudioSpectrumMonitor.shared().endConsuming()
        }
    }

    private func deliverSystemAudioSpectrum() {
        guard isLoaded, !isPaused, isConsumingSystemAudio else { return }
        var samples = [Float](repeating: 0, count: 128)
        if hasSystemAudioMonitorLease {
            samples.withUnsafeMutableBufferPointer { buffer in
                guard let baseAddress = buffer.baseAddress else { return }
                _ = KeiraSystemAudioSpectrumMonitor.shared().copyLatestSpectrum(
                    baseAddress,
                    count: UInt(buffer.count)
                )
            }
        }
        let payload = samples.map { String($0) }.joined(separator: ",")
        webView.evaluateJavaScript(
            "globalThis.__keiraDeliverSystemAudio?.([\(payload)]);"
        )
    }

    private func updateMediaRegistration(kind: String, registered: Bool) {
        if kind == "thumbnail" { session?.newThumbnailListener() }
        if registered {
            mediaListenerRegistrations.insert(kind)
        } else {
            mediaListenerRegistrations.remove(kind)
        }
        updateMediaIntegrationDelivery()
    }

    private func updateMediaIntegrationDelivery() {
        guard isLoaded, !mediaListenerRegistrations.isEmpty else {
            stopMediaIntegrationDelivery()
            return
        }
        guard mediaIntegrationEnabled else {
            deliverMediaIntegrationSnapshot(.disabled)
            return
        }
        guard !isPaused else {
            stopMediaIntegrationDelivery()
            return
        }
        startMediaIntegrationDelivery()
    }

    private func startMediaIntegrationDelivery() {
        guard mediaIntegrationTask == nil else { return }
        let snapshotProvider: @Sendable () async -> WebMediaIntegrationSnapshot
        if let mediaSnapshot { snapshotProvider = mediaSnapshot }
        else if session?.prefersMusic == true { snapshotProvider = WebMediaIntegrationProvider.currentMusicSnapshot }
        else { snapshotProvider = WebMediaIntegrationProvider.currentSnapshot }
        mediaIntegrationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let snapshot = await snapshotProvider()
                guard !Task.isCancelled else { return }
                guard let self else { return }
                self.deliverMediaIntegrationSnapshot(snapshot)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func stopMediaIntegrationDelivery() {
        mediaIntegrationTask?.cancel()
        mediaIntegrationTask = nil
        session?.resetMedia()
    }

    private func deliverMediaIntegrationSnapshot(_ snapshot: WebMediaIntegrationSnapshot) {
        guard isLoaded else { return }
        let include = session?.update(snapshot, wantsArt: mediaListenerRegistrations.contains("thumbnail")) ?? true
        guard let payload = snapshot.javascriptPayload(includeThumbnail: include) else { return }
        webView.evaluateJavaScript("globalThis.__keiraDeliverMediaSnapshot?.(\(payload));")
    }

    private func synchronizeDirectoryProperties() {
        var nextFilesByProperty: [String: Set<String>] = [:]
        for (propertyName, value) in userProperties {
            guard case let .string(rawPath) = value,
                  let files = safeDirectoryFiles(at: rawPath) else { continue }
            let nextFiles = Set(files.map(\.path))
            nextFilesByProperty[propertyName] = nextFiles
            let previousFiles = directoryFilesByProperty[propertyName] ?? []
            deliverDirectoryChange(
                propertyName: propertyName,
                addedOrChanged: Array(nextFiles.subtracting(previousFiles)).sorted(),
                removed: Array(previousFiles.subtracting(nextFiles)).sorted()
            )
        }
        for (propertyName, previousFiles) in directoryFilesByProperty
        where nextFilesByProperty[propertyName] == nil {
            deliverDirectoryChange(
                propertyName: propertyName,
                addedOrChanged: [],
                removed: Array(previousFiles).sorted()
            )
        }
        directoryFilesByProperty = nextFilesByProperty
    }

    private func deliverDirectoryChange(
        propertyName: String,
        addedOrChanged: [String],
        removed: [String]
    ) {
        guard let nameJSON = Self.jsonLiteral(propertyName),
              let addedJSON = Self.jsonLiteral(addedOrChanged),
              let removedJSON = Self.jsonLiteral(removed) else { return }
        if !addedOrChanged.isEmpty {
            webView.evaluateJavaScript(
                "window.wallpaperPropertyListener?.userDirectoryFilesAddedOrChanged?.(\(nameJSON), \(addedJSON));"
            )
        }
        if !removed.isEmpty {
            webView.evaluateJavaScript(
                "window.wallpaperPropertyListener?.userDirectoryFilesRemoved?.(\(nameJSON), \(removedJSON));"
            )
        }
    }

    private func respondToRandomFileRequest(propertyName: String, requestID: Int) {
        let files: [URL]
        if case let .string(rawPath) = userProperties[propertyName] {
            files = safeDirectoryFiles(at: rawPath) ?? []
        } else {
            files = []
        }
        let selectedPath = files.randomElement()?.path ?? ""
        guard let propertyJSON = Self.jsonLiteral(propertyName),
              let pathJSON = Self.jsonLiteral(selectedPath) else { return }
        webView.evaluateJavaScript(
            "globalThis.__keiraResolveRandomFile?.(\(requestID), \(propertyJSON), \(pathJSON));"
        )
    }

    /// Only directories already inside the wallpaper's granted read root are
    /// exposed. External selections must first be imported into a Keira-owned,
    /// bounded project cache by the property layer; this renderer never widens
    /// WebKit's filesystem grant from a string supplied by untrusted content.
    private func safeDirectoryFiles(at rawPath: String) -> [URL]? {
        guard !rawPath.isEmpty else { return [] }
        let directory = URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL
        let root = projectDirectoryURL.standardizedFileURL
        guard directory.path == root.path || directory.path.hasPrefix(root.path + "/") else {
            return nil
        }
        guard let values = try? directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ]), values.isDirectory == true, values.isSymbolicLink != true else {
            return nil
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return children.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else { return nil }
            return url.standardizedFileURL
        }
        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        .prefix(512)
        .map { $0 }
    }

    private struct PreparedReadRoot {
        let entryURL: URL
        let projectDirectoryURL: URL
        let userProperties: [String: JSONValue]
        let stagedReadRootURL: URL?
        let stagedPropertyOverrides: [String: JSONValue]
    }

    /// WebKit grants a local page access to one directory tree. When a user
    /// explicitly selects content outside the wallpaper, clone the Web project
    /// into a temporary Keira-owned tree and import only that selected content
    /// beside it. This keeps `file:///` compatibility without granting an
    /// untrusted wallpaper access to the user's home directory.
    private static func prepareReadRoot(
        entryURL: URL,
        projectDirectoryURL: URL,
        userProperties: [String: JSONValue],
        filePropertyIDs: Set<String>,
        directoryPropertyIDs: Set<String>
    ) -> PreparedReadRoot {
        let selectableIDs = filePropertyIDs.union(directoryPropertyIDs)
        let root = projectDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let selectedURLs: [String: URL] = Dictionary(uniqueKeysWithValues:
            selectableIDs.compactMap { propertyID in
                guard case let .string(path) = userProperties[propertyID], !path.isEmpty else {
                    return nil
                }
                let URL = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
                return (propertyID, URL)
            }
        )
        let hasExternalSelection = selectedURLs.values.contains {
            $0.path != root.path && !$0.path.hasPrefix(root.path + "/")
        }
        guard hasExternalSelection else {
            return PreparedReadRoot(
                entryURL: entryURL,
                projectDirectoryURL: projectDirectoryURL,
                userProperties: userProperties,
                stagedReadRootURL: nil,
                stagedPropertyOverrides: [:]
            )
        }

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Keira-Web-\(UUID().uuidString)", isDirectory: true)
        let stagedProject = stagingRoot.appendingPathComponent("project", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: stagingRoot,
                withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: root, to: stagedProject)
            try removeSymbolicLinks(under: stagedProject)

            let relativeEntryPath = String(entryURL.standardizedFileURL.path
                .dropFirst(projectDirectoryURL.standardizedFileURL.path.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let stagedEntry = stagedProject.appendingPathComponent(relativeEntryPath)
            var preparedProperties = userProperties
            let importedRoot = stagedProject.appendingPathComponent(
                ".keira-user-content",
                isDirectory: true
            )
            try FileManager.default.createDirectory(
                at: importedRoot,
                withIntermediateDirectories: true
            )

            for (propertyID, selectedURL) in selectedURLs {
                if selectedURL.path == root.path || selectedURL.path.hasPrefix(root.path + "/") {
                    let relative = String(selectedURL.path.dropFirst(root.path.count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    preparedProperties[propertyID] = .string(
                        stagedProject.appendingPathComponent(relative).path
                    )
                    continue
                }
                let propertyDestination = importedRoot.appendingPathComponent(
                    safeStagingComponent(propertyID),
                    isDirectory: directoryPropertyIDs.contains(propertyID)
                )
                let importedURL: URL
                if directoryPropertyIDs.contains(propertyID) {
                    try importDirectorySelection(selectedURL, to: propertyDestination)
                    importedURL = propertyDestination
                } else {
                    let values = try selectedURL.resourceValues(forKeys: [
                        .isRegularFileKey, .isSymbolicLinkKey,
                    ])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else {
                        preparedProperties[propertyID] = .string("")
                        continue
                    }
                    try FileManager.default.createDirectory(
                        at: propertyDestination,
                        withIntermediateDirectories: true
                    )
                    importedURL = propertyDestination.appendingPathComponent(
                        selectedURL.lastPathComponent
                    )
                    try FileManager.default.copyItem(at: selectedURL, to: importedURL)
                }
                preparedProperties[propertyID] = .string(importedURL.path)
            }
            return PreparedReadRoot(
                entryURL: stagedEntry,
                projectDirectoryURL: stagedProject,
                userProperties: preparedProperties,
                stagedReadRootURL: stagingRoot,
                stagedPropertyOverrides: Dictionary(uniqueKeysWithValues:
                    selectedURLs.keys.compactMap { propertyID in
                        preparedProperties[propertyID].map { (propertyID, $0) }
                    }
                )
            )
        } catch {
            try? FileManager.default.removeItem(at: stagingRoot)
            var sanitizedProperties = userProperties
            for propertyID in selectedURLs.keys {
                sanitizedProperties[propertyID] = .string("")
            }
            logger.error("Could not stage user-selected Web content: \(error.localizedDescription, privacy: .public)")
            return PreparedReadRoot(
                entryURL: entryURL,
                projectDirectoryURL: projectDirectoryURL,
                userProperties: sanitizedProperties,
                stagedReadRootURL: nil,
                stagedPropertyOverrides: selectedURLs.mapValues { _ in .string("") }
            )
        }
    }

    private static func importDirectorySelection(_ source: URL, to destination: URL) throws {
        let directoryValues = try source.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let children = try FileManager.default.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )
        var importedCount = 0
        for child in children.sorted(by: { $0.path < $1.path }) where importedCount < 512 {
            let values = try child.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let target = destination.appendingPathComponent(child.lastPathComponent)
            guard !FileManager.default.fileExists(atPath: target.path) else { continue }
            try FileManager.default.copyItem(at: child, to: target)
            importedCount += 1
        }
    }

    private static func removeSymbolicLinks(under root: URL) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for case let itemURL as URL in enumerator {
            let values = try itemURL.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                try FileManager.default.removeItem(at: itemURL)
            }
        }
    }

    private static func safeStagingComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let scalars = value.unicodeScalars.map {
            allowed.contains($0) ? Character(String($0)) : Character("_")
        }
        let result = String(scalars.prefix(80))
        return result.isEmpty || result == "." || result == ".." ? UUID().uuidString : result
    }

    private static func jsonLiteral(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(
                withJSONObject: value,
                options: [.fragmentsAllowed]
              ),
              let result = String(data: data, encoding: .utf8) else { return nil }
        return result
    }

    private static func desktopPointerEventJSON(_ event: DesktopPointerEvent) -> String? {
        let modifiers = event.modifiers
        let object: [String: Any] = [
            "phase": event.phase.rawValue,
            "x": min(1, max(0, event.normalizedLocation.x)),
            "y": min(1, max(0, event.normalizedLocation.y)),
            "detail": max(1, event.clickCount),
            "shiftKey": modifiers.contains(.shift),
            "ctrlKey": modifiers.contains(.control),
            "altKey": modifiers.contains(.option),
            "metaKey": modifiers.contains(.command),
        ]
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        return string
    }

    static let bootstrapScript = #"""
    (() => {
      if (window === window.top) {
        // A Windows console cell is 1126/2048 em, versus Menlo's 1233/2048.
        // Keep the declared font size and line height. Only replace the UA
        // code font, at zero specificity and before author styles.
        if (typeof document !== 'undefined' && document.addEventListener) {
          // Kinetic text often measures its line boxes while parsing. Install
          // local substitutes before those measurements. Later author faces
          // take priority, and no font URL needs network or file access.
          if (typeof MutationObserver === 'function') {
            const installFaces = () => {
              if (!document.head) return;
              observer.disconnect();
              const faces = document.createElement('style');
              // Bahnschrift keeps its advances across weights. Windows
              // measurements of the same numeral run at 80px were 379px
              // condensed and 431px normal. Helvetica Neue Condensed Bold
              // also keeps the weight and punctuation height of the narrow
              // face. Keep DIN Alternate for the regular width.
              faces.textContent = `
                @font-face {
                  font-family: Bahnschrift;
                  font-weight: 600 900;
                  font-stretch: condensed;
                  src: local("HelveticaNeue-CondensedBold"), local("DINAlternate-Bold"), local("AvenirNextCondensed-DemiBold");
                  size-adjust: 94%;
                  ascent-override: 84%;
                  descent-override: 25%;
                }
                @font-face {
                  font-family: Bahnschrift;
                  font-weight: 100 500;
                  font-stretch: condensed;
                  src: local("AvenirNextCondensed-Medium");
                  size-adjust: 97%;
                  ascent-override: 84%;
                  descent-override: 23%;
                }
                @font-face {
                  font-family: Bahnschrift;
                  font-weight: 600 900;
                  src: local("DINAlternate-Bold"), local("HelveticaNeue-Bold");
                  size-adjust: 106%;
                  ascent-override: 83%;
                  descent-override: 25%;
                }
                @font-face {
                  font-family: Bahnschrift;
                  font-weight: 100 500;
                  src: local("HelveticaNeue-Medium");
                  size-adjust: 94%;
                  ascent-override: 84%;
                  descent-override: 25%;
                }
                @font-face {
                  font-family: Bahnschrift;
                  font-weight: 100 900;
                  font-stretch: condensed normal;
                  src: local("Bahnschrift");
                }
                @font-face {
                  font-family: Consolas;
                  src: local("Menlo-Regular");
                  size-adjust: 91.32%;
                }
                @font-face {
                  font-family: Consolas;
                  src: local("Consolas");
                }`;
              document.head.prepend(faces);
            };
            const observer = new MutationObserver(installFaces);
            observer.observe(document, {childList: true, subtree: true});
            installFaces();
          }
          document.addEventListener('DOMContentLoaded', () => {
            if (!document.head || !document.querySelector('pre,code,kbd,samp')) return;
            const style = document.createElement('style');
            style.textContent = `
              @font-face {
                font-family: KeiraMonoFallback;
                src: local("Menlo-Regular");
                size-adjust: 91.32%;
              }
              :where(pre,code,kbd,samp) {
                font-family: Consolas, KeiraMonoFallback, monospace;
              }`;
            document.head.prepend(style);
          }, {once: true});
        }
        // A deferred wallpaper may install its listener after native navigation
        // completes. Keep the updates it has not accepted yet and coalesce
        // properties by ID. Already handled events stay handled when a page
        // reassigns its listener during normal rendering.
        const methods = ['applyGeneralProperties', 'applyUserProperties', 'setPaused'];
        const waiting = new Map();
        let listener = window.wallpaperPropertyListener;
        let dispatching = false;
        let changedDuringDispatch = false;
        let scheduled = false;
        const scheduleDelivery = () => {
          if (scheduled || !waiting.size) return;
          scheduled = true;
          queueMicrotask(() => {
            scheduled = false;
            deliver();
          });
        };
        const deliver = () => {
          if (dispatching) return;
          dispatching = true;
          changedDuringDispatch = false;
          let deliveredAny = false;
          try {
            for (const method of methods) {
              if (!waiting.has(method)) continue;
              const payload = waiting.get(method);
              try {
                const target = window.wallpaperPropertyListener;
                const callback = target?.[method];
                if (typeof callback !== 'function') continue;
                callback.call(target, payload);
                if (waiting.get(method) === payload) {
                  waiting.delete(method);
                  deliveredAny = true;
                }
              } catch (_) {
                // A different listener may be installed after this fails.
              }
            }
          } finally {
            dispatching = false;
            if (changedDuringDispatch && deliveredAny) scheduleDelivery();
          }
        };
        Object.defineProperty(window, 'wallpaperPropertyListener', {
          configurable: true,
          enumerable: true,
          get() { return listener; },
          set(value) {
            listener = value;
            if (dispatching) changedDuringDispatch = true;
            else scheduleDelivery();
          }
        });
        Object.defineProperty(globalThis, '__keiraPropertyDelivery', {
          value: Object.freeze({
            receive(method, payload) {
              if (!methods.includes(method)) return;
              if (method === 'applyUserProperties' && waiting.has(method)) {
                payload = { ...waiting.get(method), ...payload };
              }
              waiting.set(method, payload);
              deliver();
            }
          })
        });
      }

      const trackedMedia = new Set();
      const connectedMedia = new WeakSet();
      const resumeAfterPause = new Set();
      const playingFallbackMedia = new Set();
      const NativeAudio = globalThis.Audio;
      const mediaPrototype = globalThis.HTMLMediaElement?.prototype;
      const nativePlay = mediaPrototype?.play;
      const nativePause = mediaPrototype?.pause;
      const nativeVolume = mediaPrototype && Object.getOwnPropertyDescriptor(mediaPrototype, 'volume');
      const nativeMuted = mediaPrototype && Object.getOwnPropertyDescriptor(mediaPrototype, 'muted');
      const pageVolumes = new WeakMap();
      const pageMuted = new WeakMap();
      const playRequests = new WeakMap();
      const blockedPlayback = new Map();
      let muted = false;
      let paused = false;
      let volume = 1;
      let playbackRate = 1;
      let audioContext = null;
      let analyser = null;
      let audioOutput = null;
      let frequencyData = null;
      let audioListener = null;
      let needsFirstAudioSample = false;
      let pendingAudioFrame = null;
      let useNativeSpectrum = false;

      const ensureAudioGraph = () => {
        if (analyser) return analyser;
        const AudioContextClass = globalThis.AudioContext || globalThis.webkitAudioContext;
        if (!AudioContextClass) return null;
        try {
          audioContext = new AudioContextClass();
          analyser = audioContext.createAnalyser();
          analyser.fftSize = 128;
          analyser.smoothingTimeConstant = 0.7;
          frequencyData = new Uint8Array(analyser.frequencyBinCount);
          // WebKit can still feed a muted element into a MediaElementSource.
          // Gate the output after analysis so visualization can continue.
          audioOutput = audioContext.createGain();
          audioOutput.gain.value = muted ? 0 : 1;
          analyser.connect(audioOutput);
          audioOutput.connect(audioContext.destination);
          audioContext.addEventListener('statechange', updateFallbackSampling);
        } catch (_) {
          audioContext = null;
          analyser = null;
          audioOutput = null;
          frequencyData = null;
        }
        return analyser;
      };

      const connectMedia = (element) => {
        if (!audioListener || useNativeSpectrum || pageMuted.get(element) || connectedMedia.has(element)) return;
        const graph = ensureAudioGraph();
        if (!graph || !audioContext) return;
        try {
          audioContext.createMediaElementSource(element).connect(graph);
          connectedMedia.add(element);
          const updatePlayingState = () => {
            if (element.paused || element.ended) {
              playingFallbackMedia.delete(element);
            } else {
              playingFallbackMedia.add(element);
            }
            updateFallbackSampling();
          };
          for (const event of ['playing', 'pause', 'ended', 'emptied']) {
            element.addEventListener(event, updatePlayingState);
          }
          updatePlayingState();
          if (!element.paused) audioContext.resume().catch(() => {});
        } catch (_) {
          // A wallpaper may already own a MediaElementSource for this element.
          // Leave its graph untouched instead of breaking its audio playback.
        }
      };

      // Keep the wallpaper's mixer separate from the inspector's master volume.
      const applyVolume = element => {
        if (nativeVolume?.set) nativeVolume.set.call(element, pageVolumes.get(element) * volume);
      };
      const installVolumeControl = element => {
        if (!nativeVolume?.get || !nativeVolume.set) return;
        pageVolumes.set(element, nativeVolume.get.call(element));
        try {
          Object.defineProperty(element, 'volume', {
            configurable: true,
            get() { return pageVolumes.get(this); },
            set(value) {
              const gain = Number(value);
              if (!(gain >= 0 && gain <= 1)) {
                // Preserve WebKit's native validation errors.
                nativeVolume.set.call(this, gain);
                return;
              }
              pageVolumes.set(this, gain);
              applyVolume(this);
            }
          });
        } catch (_) {
          // A wallpaper may have installed its own non-configurable mixer.
        }
        applyVolume(element);
      };

      // The editor uses silent video textures. Turning on wallpaper sound
      // must not unmute those clips or attach them to the fallback analyser.
      const applyMute = element => {
        const value = muted || pageMuted.get(element);
        if (nativeMuted?.set) nativeMuted.set.call(element, value);
        else element.muted = value;
      };
      const installMuteControl = element => {
        pageMuted.set(element, Boolean(element.muted));
        if (nativeMuted?.get && nativeMuted?.set) {
          try {
            Object.defineProperty(element, 'muted', {
              configurable: true,
              get() { return nativeMuted.get.call(this); },
              set(value) {
                pageMuted.set(this, Boolean(value));
                applyMute(this);
                if (!value) connectMedia(this);
              }
            });
          } catch (_) {}
        }
        applyMute(element);
      };

      const trackMedia = (element) => {
        if (!element || trackedMedia.has(element)) return element;
        trackedMedia.add(element);
        installMuteControl(element);
        installVolumeControl(element);
        element.playbackRate = playbackRate;
        if (paused && !element.paused) {
          resumeAfterPause.add(element);
          nativePause.call(element);
        }
        connectMedia(element);
        return element;
      };

      const scanMedia = () => {
        document.querySelectorAll?.('audio,video').forEach(trackMedia);
      };

      if (NativeAudio) {
        const KeiraAudio = function(...args) {
          return trackMedia(new NativeAudio(...args));
        };
        KeiraAudio.prototype = NativeAudio.prototype;
        try { Object.setPrototypeOf(KeiraAudio, NativeAudio); } catch (_) {}
        try { globalThis.Audio = KeiraAudio; } catch (_) {}
      }

      // WebKit can reject detached Audio.play() during initial page load.
      // Retry the requested source once from the host, after mute and volume
      // have been delivered. A later pause or source change cancels the retry.
      const cancelPlaybackRequest = element => {
        playRequests.delete(element);
        const pending = blockedPlayback.get(element);
        blockedPlayback.delete(element);
        pending?.reject(new DOMException('Playback cancelled', 'AbortError'));
      };
      const retryPlayback = () => {
        if (paused || !blockedPlayback.size) return;
        audioContext?.resume?.().catch(() => {});
        for (const [element, request] of blockedPlayback) {
          if (element.src !== request.src) {
            cancelPlaybackRequest(element);
            continue;
          }
          blockedPlayback.delete(element);
          request.resolve(nativePlay.call(element));
        }
      };
      if (mediaPrototype && nativePlay && nativePause) {
        mediaPrototype.pause = function() {
          cancelPlaybackRequest(this);
          resumeAfterPause.delete(this);
          return nativePause.call(this);
        };
        mediaPrototype.play = function(...args) {
          trackMedia(this);
          cancelPlaybackRequest(this);
          const bridge = window === window.top && globalThis.webkit?.messageHandlers?.keiraAudioRegistration;
          if (!bridge) {
            audioContext?.resume?.().catch(() => {});
            return nativePlay.apply(this, args);
          }
          resumeAfterPause.delete(this);
          const src = this.src;
          const token = {};
          playRequests.set(this, token);
          const deferPlayback = () => new Promise((resolve, reject) => {
            blockedPlayback.set(this, { src, resolve, reject });
            if (!paused && blockedPlayback.size === 1) bridge.postMessage({ command: 'retryPlayback' });
          });
          if (paused) return deferPlayback();
          audioContext?.resume?.().catch(() => {});
          return nativePlay.apply(this, args).catch(error => {
            if (error.name !== 'NotAllowedError' || playRequests.get(this) !== token || this.src !== src) throw error;
            return deferPlayback();
          });
        };
      }

      const installMediaObserver = () => {
        scanMedia();
        if (document.documentElement && globalThis.MutationObserver) {
          new MutationObserver(scanMedia).observe(document.documentElement, {
            childList: true,
            subtree: true
          });
        }
      };
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', installMediaObserver, { once: true });
      } else {
        installMediaObserver();
      }

      const canSampleFallback = () => audioListener && !useNativeSpectrum && !paused &&
        playingFallbackMedia.size > 0 && audioContext?.state === 'running';

      function updateFallbackSampling() {
        if (canSampleFallback()) {
          if (pendingAudioFrame === null) pendingAudioFrame = requestAnimationFrame(sampleAudio);
        } else if (pendingAudioFrame !== null) {
          cancelAnimationFrame(pendingAudioFrame);
          pendingAudioFrame = null;
        }
      }

      function sampleAudio() {
        pendingAudioFrame = null;
        if (!canSampleFallback() || !analyser || !frequencyData) return;
        analyser.getByteFrequencyData(frequencyData);
        // A page-local analyser downmixes its inputs. Report its 64 bins on
        // both sides so stereo-aware wallpapers still read the expected shape.
        const bins = Array.from(frequencyData, value => value / 255);
        try { audioListener(bins.concat(bins)); } catch (_) {}
        updateFallbackSampling();
      }

      const deliverFirstAudioSample = () => {
        if (!needsFirstAudioSample || !audioListener || paused) return;
        needsFirstAudioSample = false;
        try { audioListener(new Array(128).fill(0)); } catch (_) {}
      };

      const pageAudio = Object.freeze({
        retryPlayback,
        resume() {
          scanMedia();
          trackedMedia.forEach(connectMedia);
          audioContext?.resume?.().catch(() => {});
        },
        setMuted(value) {
          muted = Boolean(value);
          if (audioOutput) audioOutput.gain.value = muted ? 0 : 1;
          scanMedia();
          trackedMedia.forEach(applyMute);
        },
        setVolume(value) {
          volume = Math.max(0, Math.min(1, Number(value) || 0));
          scanMedia();
          trackedMedia.forEach(applyVolume);
        },
        setPlaybackRate(value) {
          playbackRate = Math.max(0.25, Math.min(2, Number(value) || 1));
          scanMedia();
          trackedMedia.forEach(element => { element.playbackRate = playbackRate; });
        },
        setPaused(value) {
          const next = Boolean(value);
          if (paused === next) {
            if (!next) retryPlayback();
            return;
          }
          paused = next;
          scanMedia();
          if (paused) {
            trackedMedia.forEach(element => {
              if (!element.paused) {
                resumeAfterPause.add(element);
                nativePause.call(element);
              }
            });
          } else {
            retryPlayback();
            const pending = Array.from(resumeAfterPause);
            resumeAfterPause.clear();
            pending.forEach(element => nativePlay?.call(element)?.catch?.(() => {}));
          }
          updateFallbackSampling();
        }
      });
      Object.defineProperty(globalThis, '__keiraPageAudio', {
        value: pageAudio,
        configurable: false,
        enumerable: false,
        writable: false
      });

      window.wallpaperRegisterAudioListener ??= function(listener) {
        audioListener = typeof listener === 'function' ? listener : null;
        window.__keiraAudioListener = audioListener;
        needsFirstAudioSample = Boolean(audioListener);
        const nativeBridge = window === window.top
          ? globalThis.webkit?.messageHandlers?.keiraAudioRegistration : undefined;
        useNativeSpectrum = Boolean(audioListener && nativeBridge);
        scanMedia();
        if (nativeBridge) {
          try {
            nativeBridge.postMessage({ command: audioListener ? 'register' : 'unregister' });
          } catch (_) {}
        } else {
          deliverFirstAudioSample();
          trackedMedia.forEach(connectMedia);
        }
        updateFallbackSampling();
      };

      Object.defineProperty(globalThis, '__keiraDeliverSystemAudio', {
        value(samples) {
          if (!audioListener || paused || !Array.isArray(samples) || samples.length !== 128) return;
          try { audioListener(samples); } catch (_) {}
        },
        configurable: false,
        enumerable: false,
        writable: false
      });
      Object.defineProperty(globalThis, '__keiraSetNativeAudioAvailable', {
        value(available) {
          useNativeSpectrum = Boolean(available);
          globalThis.__keiraSystemAudioMode = useNativeSpectrum ? 'system' : 'page-fallback';
          deliverFirstAudioSample();
          if (!useNativeSpectrum && audioListener) {
            trackedMedia.forEach(connectMedia);
          }
          updateFallbackSampling();
        },
        configurable: false,
        enumerable: false,
        writable: false
      });

      const downTargets = new Map();
      let buttons = 0;
      const dispatchMouseEvent = (target, type, init) => {
        if (globalThis.PointerEvent && type.startsWith('pointer')) {
          target.dispatchEvent(new PointerEvent(type, {
            ...init,
            pointerId: 1,
            pointerType: 'mouse',
            isPrimary: true
          }));
        } else if (!type.startsWith('pointer')) {
          target.dispatchEvent(new MouseEvent(type, init));
        }
      };
      const pointerController = Object.freeze({
        dispatch(input) {
          const x = Math.max(0, Math.min(globalThis.innerWidth - 0.001, input.x * globalThis.innerWidth));
          const y = Math.max(0, Math.min(globalThis.innerHeight - 0.001, input.y * globalThis.innerHeight));
          const target = document.elementFromPoint(x, y) || document.body || document.documentElement;
          if (!target) return false;

          const right = input.phase === 'rightDown' || input.phase === 'rightUp';
          const button = right ? 2 : 0;
          const bit = right ? 2 : 1;
          const isDown = input.phase === 'leftDown' || input.phase === 'rightDown';
          const isUp = input.phase === 'leftUp' || input.phase === 'rightUp';
          if (isDown) buttons |= bit;
          const init = {
            bubbles: true,
            cancelable: true,
            composed: true,
            view: globalThis,
            clientX: x,
            clientY: y,
            screenX: x,
            screenY: y,
            button,
            buttons,
            detail: input.detail || 1,
            shiftKey: Boolean(input.shiftKey),
            ctrlKey: Boolean(input.ctrlKey),
            altKey: Boolean(input.altKey),
            metaKey: Boolean(input.metaKey)
          };

          if (input.phase === 'move') {
            dispatchMouseEvent(target, 'pointermove', init);
            dispatchMouseEvent(target, 'mousemove', init);
          } else if (isDown) {
            pageAudio.resume();
            downTargets.set(button, target);
            try { target.focus?.({ preventScroll: true }); } catch (_) {}
            dispatchMouseEvent(target, 'pointerdown', init);
            dispatchMouseEvent(target, 'mousedown', init);
          } else if (isUp) {
            dispatchMouseEvent(target, 'pointerup', init);
            dispatchMouseEvent(target, 'mouseup', init);
            buttons &= ~bit;
            const downTarget = downTargets.get(button);
            downTargets.delete(button);
            if (downTarget === target) {
              const clickInit = { ...init, buttons: 0 };
              dispatchMouseEvent(target, right ? 'contextmenu' : 'click', clickInit);
            }
          }
          return true;
        }
      });
      Object.defineProperty(globalThis, '__keiraDesktopPointer', {
        value: pointerController,
        configurable: false,
        enumerable: false,
        writable: false
      });

      const randomFileCallbacks = new Map();
      let nextRandomFileRequestID = 0;
      window.wallpaperRequestRandomFileForProperty ??= function(propertyName, callback) {
        if (typeof callback !== 'function') return;
        do {
          nextRandomFileRequestID = (nextRandomFileRequestID + 1) >>> 0;
        } while (nextRandomFileRequestID === 0 || randomFileCallbacks.has(nextRandomFileRequestID));
        randomFileCallbacks.set(nextRandomFileRequestID, callback);
        const bridge = globalThis.webkit?.messageHandlers?.keiraFileRequest;
        if (!bridge) {
          randomFileCallbacks.delete(nextRandomFileRequestID);
          try { callback(''); } catch (_) {}
          return;
        }
        try {
          bridge.postMessage({
            command: 'random',
            propertyName: String(propertyName || ''),
            requestID: nextRandomFileRequestID
          });
        } catch (_) {
          randomFileCallbacks.delete(nextRandomFileRequestID);
          try { callback(''); } catch (_) {}
        }
      };
      Object.defineProperty(globalThis, '__keiraResolveRandomFile', {
        value(requestID, propertyName, filePath) {
          const callback = randomFileCallbacks.get(Number(requestID) >>> 0);
          randomFileCallbacks.delete(Number(requestID) >>> 0);
          if (!callback) return;
          try { callback(String(propertyName || ''), String(filePath || '')); } catch (_) {}
        },
        configurable: false,
        enumerable: false,
        writable: false
      });
      window.wallpaperOpenUrl ??= function() {};

      const mediaListeners = {
        status: null,
        properties: null,
        thumbnail: null,
        playback: null,
        timeline: null
      };
      const mediaSignatures = Object.create(null);
      const mediaBridge = globalThis.webkit?.messageHandlers?.keiraMediaRegistration;
      const registerMediaListener = (kind, listener) => {
        mediaListeners[kind] = typeof listener === 'function' ? listener : null;
        delete mediaSignatures[kind];
        if (mediaBridge) {
          try {
            mediaBridge.postMessage({
              kind,
              command: mediaListeners[kind] ? 'register' : 'unregister'
            });
          } catch (_) {}
        }
      };

      window.wallpaperRegisterMediaStatusListener ??= listener =>
        registerMediaListener('status', listener);
      window.wallpaperRegisterMediaPropertiesListener ??= listener =>
        registerMediaListener('properties', listener);
      window.wallpaperRegisterMediaThumbnailListener ??= listener =>
        registerMediaListener('thumbnail', listener);
      window.wallpaperRegisterMediaPlaybackListener ??= listener =>
        registerMediaListener('playback', listener);
      window.wallpaperRegisterMediaTimelineListener ??= listener =>
        registerMediaListener('timeline', listener);

      const playback = Object.freeze({ STOPPED: 0, PLAYING: 1, PAUSED: 2 });
      window.wallpaperMediaIntegration ??= {};
      Object.assign(window.wallpaperMediaIntegration, {
        PLAYBACK_STOPPED: playback.STOPPED,
        PLAYBACK_PLAYING: playback.PLAYING,
        PLAYBACK_PAUSED: playback.PAUSED,
        playback
      });
      Object.defineProperty(globalThis, '__keiraDeliverMediaSnapshot', {
        value(snapshot) {
          if (!snapshot || typeof snapshot !== 'object') return;
          for (const kind of Object.keys(mediaListeners)) {
            const event = snapshot[kind];
            if (!event || !mediaListeners[kind]) continue;
            let signature;
            try { signature = JSON.stringify(event); } catch (_) { continue; }
            if (mediaSignatures[kind] === signature && kind !== 'timeline') continue;
            mediaSignatures[kind] = signature;
            try { mediaListeners[kind](event); } catch (_) {}
          }
        },
        configurable: false,
        enumerable: false,
        writable: false
      });
    })();
    """#

    /// Wallpaper Engine's general-properties callback communicates the chosen FPS, but
    /// web wallpapers conventionally drive their render loops with requestAnimationFrame.
    /// Wake near each requested deadline and use a native animation callback for display
    /// alignment rather than polling every refresh, which matters on high-refresh displays.
    static func frameRateLimiterScript(frameRate: Int, contentScale: CGFloat? = nil) -> String {
        let supportedFrameRate = (PlaybackFrameRate(rawValue: frameRate) ?? .fps30).framesPerSecond
        let pixelRatioLimit = contentScale.flatMap { scale in
            scale.isFinite ? String(Double(min(4, max(0.5, scale)))) : nil
        } ?? "null"

        return #"""
        (() => {
          // Respect the requested backing resolution in wallpapers that size
          // canvases from devicePixelRatio while keeping CSS coordinates intact.
          const pixelRatioLimit = \#(pixelRatioLimit);
          if (pixelRatioLimit !== null) {
            let owner = globalThis;
            let descriptor;
            while (owner && !descriptor) {
              descriptor = Object.getOwnPropertyDescriptor(owner, 'devicePixelRatio');
              owner = Object.getPrototypeOf(owner);
            }
            if (descriptor) {
              const readRatio = descriptor.get?.bind(globalThis) ?? (() => descriptor.value);
              try {
                Object.defineProperty(globalThis, 'devicePixelRatio', {
                  configurable: true,
                  enumerable: descriptor.enumerable,
                  get: () => Math.min(readRatio(), pixelRatioLimit)
                });
              } catch (_) {}
            }
          }
          const nativeRequestAnimationFrame = globalThis.requestAnimationFrame.bind(globalThis);
          const nativeCancelAnimationFrame = globalThis.cancelAnimationFrame.bind(globalThis);
          const nativeSetTimeout = globalThis.setTimeout.bind(globalThis);
          const nativeClearTimeout = globalThis.clearTimeout.bind(globalThis);
          const frameInterval = 1000 / \#(supportedFrameRate);
          const schedulingLead = Math.min(4, frameInterval / 4);

          let nextHandle = 0;
          let timeoutHandle = null;
          let nativeFrameHandle = null;
          let lastFrameTimestamp = null;
          let paused = false;
          const callbacks = new Map();

          const clearScheduledFrame = () => {
            if (timeoutHandle !== null) {
              nativeClearTimeout(timeoutHandle);
              timeoutHandle = null;
            }
            if (nativeFrameHandle !== null) {
              nativeCancelAnimationFrame(nativeFrameHandle);
              nativeFrameHandle = null;
            }
          };

          const reportException = (error) => {
            nativeSetTimeout(() => { throw error; }, 0);
          };

          const schedule = () => {
            if (paused || callbacks.size === 0 || timeoutHandle !== null || nativeFrameHandle !== null) {
              return;
            }

            const elapsed = lastFrameTimestamp === null
              ? Number.POSITIVE_INFINITY
              : Math.max(0, globalThis.performance.now() - lastFrameTimestamp);
            const remaining = frameInterval - elapsed;
            if (remaining <= schedulingLead) {
              requestNativeFrame();
              return;
            }

            timeoutHandle = nativeSetTimeout(requestNativeFrame, remaining - schedulingLead);
          };

          const runCallbacks = (timestamp) => {
            nativeFrameHandle = null;
            if (paused || callbacks.size === 0) {
              return;
            }

            // WebKit reports whole milliseconds on some displays. At 30 fps,
            // 33, 33, 34 ms is a valid sequence. Carry fractional time forward
            // without trying to catch up after a genuinely missed callback.
            const due = lastFrameTimestamp === null ? timestamp : lastFrameTimestamp + frameInterval;
            if (timestamp + 0.75 < due) {
              schedule();
              return;
            }

            lastFrameTimestamp = timestamp < due + 1 ? due : timestamp;
            const callbackHandles = Array.from(callbacks.keys());
            for (const handle of callbackHandles) {
              if (paused) {
                break;
              }
              const callback = callbacks.get(handle);
              if (callback === undefined) {
                continue;
              }
              callbacks.delete(handle);
              try {
                callback(timestamp);
              } catch (error) {
                reportException(error);
              }
            }
            schedule();
          };

          function requestNativeFrame() {
            timeoutHandle = null;
            if (paused || callbacks.size === 0 || nativeFrameHandle !== null) {
              return;
            }
            nativeFrameHandle = nativeRequestAnimationFrame(runCallbacks);
          }

          const allocateHandle = () => {
            do {
              nextHandle = (nextHandle + 1) >>> 0;
            } while (nextHandle === 0 || callbacks.has(nextHandle));
            return nextHandle;
          };

          globalThis.requestAnimationFrame = (callback) => {
            if (typeof callback !== 'function') {
              throw new TypeError('requestAnimationFrame callback must be a function');
            }
            const handle = allocateHandle();
            callbacks.set(handle, callback);
            schedule();
            return handle;
          };

          globalThis.cancelAnimationFrame = (handle) => {
            callbacks.delete(Number(handle) >>> 0);
            if (callbacks.size === 0) {
              clearScheduledFrame();
            }
          };

          Object.defineProperty(globalThis, '__keiraAnimationFrameController', {
            value: Object.freeze({
              framesPerSecond: \#(supportedFrameRate),
              setPaused(value) {
                const shouldPause = Boolean(value);
                if (paused === shouldPause) {
                  return;
                }
                paused = shouldPause;
                if (paused) {
                  clearScheduledFrame();
                } else {
                  schedule();
                }
              }
            }),
            configurable: false,
            enumerable: false,
            writable: false
          });
        })();
        """#
    }

    /// Content rules cover URL loads but WebKit's WebRTC stack can open sockets directly.
    /// Remove its script-visible entry points before any wallpaper script executes.
    static let networkIsolationScript = #"""
    (() => {
      globalThis.__keiraNetworkIsolation = 'active';
      const disable = (name) => {
        try { globalThis[name] = undefined; } catch (_) {}
        try {
          Object.defineProperty(globalThis, name, {
            value: undefined,
            configurable: false,
            enumerable: false,
            writable: false
          });
        } catch (_) {}
      };
      [
        'RTCPeerConnection',
        'webkitRTCPeerConnection',
        'RTCDataChannel',
        'WebTransport'
      ].forEach(disable);
      ['Worker', 'SharedWorker'].forEach(disable);
    })();
    """#
}

private struct UncheckedSendableRuleList: @unchecked Sendable {
    let value: WKContentRuleList
}

extension WebWallpaperRenderer: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !isReleased, !hasReportedTerminalFailure else { return }
        coverWebContent()
        hasSystemAudioListener = false
        stopSystemAudioDelivery()
        stopMediaIntegrationDelivery()
        mediaListenerRegistrations.removeAll()
        directoryFilesByProperty.removeAll()
        propertyState.resetDelivery()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard !isReleased, !hasReportedTerminalFailure, recheckTask == nil else { return }
        guard isPaused else {
            session?.prepareDocument()
            return
        }
        webView.evaluateJavaScript(
            "globalThis.__keiraAnimationFrameController?.setPaused(true);"
        )
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isReleased, !hasReportedTerminalFailure, recheckTask == nil else { return }
        markInitialNavigationComplete()
        isLoaded = true
        if !isPaused { session?.start() }
        applyRuntimeConfiguration()
        let language = WallpaperEngineLanguage.preferredCode()
        webView.evaluateJavaScript(
            "globalThis.__keiraPropertyDelivery?.receive('applyGeneralProperties', {fps: \(frameRate), language: '\(language)'});"
        )
        deliverUserProperties()
        notifyPaused(isPaused)
        updateSystemAudioDelivery()
        updateMediaIntegrationDelivery()
        revealAfterFirstPaint()
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        if (error as? URLError)?.code == .cancelled, hasCompletedInitialNavigation { return }
        reportTerminalFailure(reason: error.localizedDescription)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        if (error as? URLError)?.code == .cancelled, hasCompletedInitialNavigation { return }
        reportTerminalFailure(reason: error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reportTerminalFailure(reason: "the WebKit content process terminated unexpectedly")
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard allowsInitialLoad, !isReleased, !hasReportedTerminalFailure,
              webView === self.webView, navigationAction.targetFrame?.isMainFrame == true,
              !navigationAction.shouldPerformDownload, let url = navigationAction.request.url,
              url.isFileURL, url.standardizedFileURL.path == entryURL.standardizedFileURL.path,
              WebServiceManifest.validEntry(url, root: projectDirectoryURL) else {
            decisionHandler(.cancel)
            return
        }
        allowsInitialLoad = false
        decisionHandler(.allow)
    }
}

extension WebWallpaperRenderer: WKUIDelegate {
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        completionHandler(nil)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }
}

extension WebWallpaperRenderer: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard !isReleased, !hasReportedTerminalFailure,
              message.webView === webView, message.frameInfo.isMainFrame,
              message.frameInfo.request.url?.standardizedFileURL.path == entryURL.standardizedFileURL.path,
              let body = message.body as? [String: Any],
              let command = body["command"] as? String else {
            return
        }
        switch message.name {
        case Self.audioRegistrationHandlerName:
            guard message.frameInfo.isMainFrame else { return }
            if command == "retryPlayback" {
                // didFinish and resume drain requests queued while loading or paused.
                guard isLoaded, !isPaused else { return }
                webView.evaluateJavaScript("globalThis.__keiraPageAudio?.retryPlayback();")
                return
            }
            guard command == "register" || command == "unregister" else { return }
            hasSystemAudioListener = command == "register"
            updateSystemAudioDelivery()
        case Self.mediaRegistrationHandlerName:
            guard message.frameInfo.isMainFrame, command == "register" || command == "unregister",
                  let kind = body["kind"] as? String,
                  ["status", "properties", "thumbnail", "playback", "timeline"].contains(kind) else {
                return
            }
            updateMediaRegistration(kind: kind, registered: command == "register")
        case Self.fileRequestHandlerName:
            guard command == "random",
                  let propertyName = body["propertyName"] as? String,
                  let requestID = (body["requestID"] as? NSNumber)?.intValue
                    ?? body["requestID"] as? Int else { return }
            respondToRandomFileRequest(propertyName: propertyName, requestID: requestID)
        default:
            break
        }
    }
}
