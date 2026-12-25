import WebKit

/// One instance per desktop renderer. The script can ask for an operation,
/// never specify the data that Keira sends to a service.
@MainActor
final class WebWallpaperSession: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "keiraWebService"
    let manifest: WebServiceManifest
    private let access: WebWallpaperAccess
    private let client: WebServiceClient
    private let entry: URL
    private weak var view: WKWebView?
    private let reload: () -> Void
    private var running = false
    private var generation = 0
    private var mediaGeneration = 0
    private var retryArtworkAfter = Date.distantPast
    private var track = WebMediaIntegrationSnapshot.stopped
    private var artwork: Task<Void, Never>?
    private var assets: Task<Void, Never>?
    private var lyrics: Task<[WebLyricRecord], Error>?
    private var weather: Task<String, Error>?
    private var replies = 0
    private var grant: WebServiceGrant { access[manifest.key] }
    var prefersMusic: Bool { manifest.lyrics && grant.lyrics }
    private var provider = "auto"

    init(
        manifest: WebServiceManifest, entry: URL, view: WKWebView, access: WebWallpaperAccess,
        client: WebServiceClient = .shared, reload: @escaping () -> Void
    ) {
        self.manifest = manifest
        self.entry = entry
        self.view = view
        self.access = access
        self.client = client
        self.reload = reload
        super.init()
        access.register(self)
        let controller = view.configuration.userContentController
        controller.addScriptMessageHandler(self, contentWorld: .page, name: Self.name)
        controller.addUserScript(
            WKUserScript(source: Self.adapter, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    func accessChanged() {
        stop()
        reload()
    }

    func prepareDocument() {
        running = true
    }

    func start() {
        guard assets == nil else { return }
        running = true
        loadAssets()
    }

    func stop() {
        generation &+= 1
        running = false
        assets?.cancel()
        assets = nil
        weather?.cancel()
        weather = nil
        resetMedia()
    }

    func resetMedia() {
        mediaGeneration &+= 1
        track = .stopped
        artwork?.cancel()
        artwork = nil
        lyrics?.cancel()
        lyrics = nil
    }

    func setProvider(_ value: String?) {
        let next = value?.lowercased() ?? "auto"
        guard provider != next else { return }
        provider = next
        mediaGeneration &+= 1
        lyrics?.cancel()
        lyrics = nil
        if manifest.lyrics {
            access.lyricStatus[manifest.key] = supportsProvider ? nil : "Unsupported provider. Choose Auto or LRCLIB."
        }
    }

    private var supportsProvider: Bool { provider == "auto" || provider == "lrclib" }

    // Send the image once per track or new listener, outside the 1 Hz timeline.
    func update(_ snapshot: WebMediaIntegrationSnapshot, wantsArt: Bool) -> Bool {
        guard running else { return true }
        let changed =
            track.title != snapshot.title || track.artist != snapshot.artist || track.albumTitle != snapshot.albumTitle
            || track.enabled != snapshot.enabled || track.contentType != snapshot.contentType
            || track.player != snapshot.player || track.sourceBundle != snapshot.sourceBundle
        let newCover = changed || track.artwork != snapshot.artwork
        if changed {
            resetMedia()
            if manifest.lyrics, supportsProvider { access.lyricStatus[manifest.key] = nil }
        }
        track = snapshot
        if newCover || !wantsArt { newThumbnailListener() }
        guard manifest.artwork, grant.artwork, wantsArt, snapshot.enabled, let source = snapshot.artwork else {
            return true
        }
        if artwork == nil, Date() >= retryArtworkAfter {
            artwork = Task { [weak self, client] in
                let result = try? await source.load(client: client)
                guard !Task.isCancelled, let self, running, grant.artwork, track.artwork == source else { return }
                guard let image = result else {
                    retryArtworkAfter = Date().addingTimeInterval(30)
                    artwork = nil
                    return
                }
                _ = try? await view?.callAsyncJavaScript(
                    "globalThis.__keiraDeliverMediaSnapshot?.({thumbnail: cover})",
                    arguments: ["cover": image.thumbnail], in: nil, contentWorld: .page)
            }
        }
        return newCover
    }

    func newThumbnailListener() {
        retryArtworkAfter = .distantPast
        artwork?.cancel()
        artwork = nil
    }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard running, replies < 8, let view, message.webView === view, message.frameInfo.isMainFrame,
            message.frameInfo.request.url?.standardizedFileURL.path == entry.standardizedFileURL.path,
            view.url?.standardizedFileURL.path == entry.standardizedFileURL.path,
            let command = message.body as? String
        else {
            replyHandler(nil, "Offline")
            return
        }
        let expected = generation
        let expectedTrack = mediaGeneration
        replies += 1
        Task { @MainActor in
            defer { replies -= 1 }
            do {
                guard generation == expected, command == "weather" || mediaGeneration == expectedTrack else {
                    throw CancellationError()
                }
                let body = try await response(for: command)
                replyHandler(body, nil)
            } catch { replyHandler(nil, "Unavailable") }
        }
    }

    func response(for command: String) async throws -> String {
        guard running else { throw CancellationError() }
        let expected = generation
        if command == "weather", manifest.weather, let location = grant.weather, location.isValid {
            if weather == nil {
                weather = Task { [client] in
                    let bytes = try await client.data(for: .weather(location))
                    guard let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                        json["current"] is [String: Any]
                    else { throw URLError(.cannotParseResponse) }
                    return String(decoding: bytes, as: UTF8.self)
                }
            }
            guard let request = weather else { throw CancellationError() }
            defer { if weather == request { weather = nil } }
            let body = try await request.value
            guard generation == expected, !request.isCancelled, running, grant.weather == location else {
                throw CancellationError()
            }
            return body
        }
        guard command == "search" || command == "get", manifest.lyrics, grant.lyrics, supportsProvider,
            track.enabled, track.contentType == "music",
            (track.player == .nowPlaying ? grant.nowPlayingLyrics == true : track.player?.isMusic != false),
            track.playbackState != .stopped, !track.title.isEmpty, !track.artist.isEmpty
        else {
            throw URLError(.noPermissionsToReadFile)
        }
        let expectedTrack = mediaGeneration
        if lyrics == nil {
            access.lyricStatus[manifest.key] = "Finding lyrics…"
            lyrics = Task { [client, track] in
                let data = try await client.data(for: .lyrics(title: track.title, artist: track.artist))
                return try WebLyricRecord.filtered(data, duration: track.duration)
            }
        }
        guard let request = lyrics else { throw CancellationError() }
        do {
            let items = try await request.value
            guard running, mediaGeneration == expectedTrack, !request.isCancelled, grant.lyrics,
                  track.player != .nowPlaying || grant.nowPlayingLyrics == true else {
                throw CancellationError()
            }
            access.lyricStatus[manifest.key] = items.isEmpty ? "No timed lyrics" : "Synced lyrics available"
            if command == "get" {
                guard let item = items.first else { return "null" }
                return String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
            }
            return String(decoding: try JSONEncoder().encode(items), as: UTF8.self)
        } catch {
            if mediaGeneration == expectedTrack, lyrics == request, !request.isCancelled {
                access.lyricStatus[manifest.key] = "Service unavailable"
                lyrics = nil
            }
            throw error
        }
    }

    private func loadAssets() {
        let fonts = grant.fonts ? manifest.fonts : []
        let images = grant.images ? manifest.images : []
        guard !fonts.isEmpty || !images.isEmpty else { return }
        assets = Task { [weak view, client] in
            for name in fonts {
                guard let data = try? await client.data(for: .font(name)), !Task.isCancelled,
                    data.starts(with: "wOF2".utf8)
                else { continue }
                _ = try? await view?.callAsyncJavaScript(
                    """
                    const font = new FontFace(family, 'url(data:font/woff2;base64,' + encoded + ')');
                    document.fonts.add(await font.load());
                    """, arguments: ["family": name, "encoded": data.base64EncodedString()], in: nil,
                    contentWorld: .page)
            }
            for id in images {
                guard let data = try? await client.data(for: .image(id)), !Task.isCancelled else { continue }
                let decoded = await Task.detached { try? WebMediaArtwork(data: data, maxSide: 1920) }.value
                guard let decoded, !Task.isCancelled else { return }
                _ = try? await view?.callAsyncJavaScript(
                    """
                    for (const img of document.images) {
                      if (img.src.split('?')[0] === 'https://images.unsplash.com/photo-' + photo) img.src = source;
                    }
                    """, arguments: ["photo": id, "source": decoded.png], in: nil, contentWorld: .page)
            }
        }
    }

    static let adapter = #"""
        (() => {
          const nativeFetch = window.fetch.bind(window);
          const bridge = window.webkit.messageHandlers.keiraWebService;
          if (!bridge) return;
          window.fetch = async function(input, options) {
            const raw = input instanceof Request ? input.url : String(input);
            let url;
            try { url = new URL(raw, document.baseURI); } catch { return nativeFetch(input, options); }
            const method = String(options?.method ?? (input instanceof Request ? input.method : 'GET')).toUpperCase();
            if (method !== 'GET' || url.username || url.password) return nativeFetch(input, options);
            let command;
            if (url.origin === 'https://lrclib.net' && ['/api/get','/api/search'].includes(url.pathname))
              command = url.pathname.slice(5);
            if (url.origin === 'https://api.open-meteo.com' && url.pathname === '/v1/forecast')
              command = 'weather';
            if (!command) return nativeFetch(input, options);
            const signal = options?.signal ?? input?.signal;
            signal?.throwIfAborted();
            const json = await bridge.postMessage(command);
            signal?.throwIfAborted();
            return new Response(json, {status:json === 'null' ? 404 : 200, headers:{'Content-Type':'application/json'}});
          };
        })();
        """#
}
