import KeiraWebTransport
import WebKit
import XCTest

@testable import Keira

private actor WebFixture {
    var requests: [WebServiceRequest] = []
    static let lyrics = Data(
        #"[{"trackName":"Test","artistName":"A+B","syncedLyrics":"[00:01] One\n[00:02] Two\n[00:03] Three","lyricsfile":"words","other":"ignore","duration":150}]"#
            .utf8)
    static let cover = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!
    static let image = "https://i.scdn.co/image/" + String(repeating: "a", count: 40)
    func load(_ request: WebServiceRequest) throws -> Data {
        requests.append(request)
        switch request {
        case .lyrics: return Self.lyrics
        case .spotifyCover, .image: return Self.cover
        case .weather: return Data(#"{"current":{"temperature_2m":3}}"#.utf8)
        default: throw URLError(.unsupportedURL)
        }
    }
}

@MainActor
final class WebWallpaperAccessTests: XCTestCase {
    func testConnectionPolicyAndTrustedInputs() {
        for ip in [
            "localhost", "0.0.0.0", "10.1.1.1", "127.0.0.1", "100.64.0.1", "169.254.169.254",
            "172.16.0.1", "192.168.1.1", "198.18.1.1", "224.0.0.1", "::", "::1", "fc00::1",
            "fe80::1", "64:ff9b::1", "::ffff:127.0.0.1", "2001:db8::1", "2002:7f00:1::1",
        ] {
            XCTAssertFalse(KeiraIsPublicAddress(ip), ip)
        }
        XCTAssertTrue(KeiraIsPublicAddress("1.1.1.1"))
        XCTAssertTrue(KeiraIsPublicAddress("2606:4700:4700::1111"))
        XCTAssertNil(WebServiceRequest.lyrics(title: "", artist: "X").url)
        XCTAssertEqual(
            WebServiceRequest.lyrics(title: "A+B", artist: "A&B").url?.query, "track_name=A%2BB&artist_name=A%26B")
        XCTAssertNotNil(WebServiceRequest.spotifyCover(WebFixture.image).url)
        for value in [
            WebFixture.image + "?key=foo", WebFixture.image + "/../", "http://i.scdn.co/image/x",
            "https://i.scdn.co.example/image/x", "https://127.0.0.1/",
        ] {
            XCTAssertNil(WebServiceRequest.spotifyCover(value).url)
        }
        XCTAssertNil(WebServiceRequest.font("../x").url)
        XCTAssertNil(WebServiceRequest.image("other").url)
        XCTAssertNil(WebServiceRequest.weather(.init(latitude: 90.1, longitude: 0)).url)
    }

    func testSettingsListOnlySupportedWebWallpapersWithSeparatePermissions() throws {
        try withTemporaryDirectory { root in
            func project(_ name: String, _ code: String, kind: WallpaperKind = .web) throws -> WallpaperProject {
                let folder = root.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent("index.html")
                try writeUTF8(code, to: file)
                return WallpaperProject(id: name, directoryURL: folder, title: name, kind: kind, entryURL: file)
            }
            let projects = try [
                project("Music", "https://lrclib.net/api/search"),
                project("Offline", "<html></html>"),
                project("Scene", "https://lrclib.net/api/search", kind: .scene),
                project("Covers", "wallpaperRegisterMediaThumbnailListener")
            ]
            let options = WebWallpaperAccessView.Option.inspect(projects)
            XCTAssertEqual(options.map(\.id), ["Covers", "Music"])
            let covers = try XCTUnwrap(options.first?.manifest)
            let music = try XCTUnwrap(options.last?.manifest)
            XCTAssertTrue(covers.artwork && !covers.lyrics)
            XCTAssertTrue(music.lyrics && !music.artwork)
            XCTAssertNotEqual(covers.key, music.key)
            let permissions = WebWallpaperAccessView.Permission.allCases
            XCTAssertEqual(permissions.filter { $0.supports(covers) }, [.artwork])
            XCTAssertEqual(permissions.filter { $0.supports(music) }, [.lyrics])
            var multiple = music
            multiple.weather = true
            multiple.fonts = ["Example"]
            XCTAssertEqual(permissions.filter { $0.supports(multiple) }, [.lyrics, .weather, .fonts])
        }
    }

    func testScopedGrantAndSourceScan() throws {
        let suite = "WebGrantTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try withTemporaryDirectory { root in
            let file = root.appendingPathComponent("index.html")
            let script = root.appendingPathComponent("main.js")
            try writeUTF8("<script src='main.js'></script>", to: file)
            try writeUTF8(
                """
                // https://lrclib.net/api/search
                // wallpaperRegisterMediaThumbnailListener
                // https://fonts.googleapis.com/css?family=NTR|Quicksand
                // https://api.open-meteo.com/v1/forecast
                """, to: script)
            let record = try XCTUnwrap(WebServiceManifest.inspect(entry: file, root: root))
            XCTAssertTrue(record.lyrics && record.artwork && record.weather)
            XCTAssertEqual(record.fonts, ["NTR", "Quicksand"])
            let preferences = WebWallpaperAccess(defaults: defaults)
            XCTAssertFalse(preferences[record.key].lyrics)
            preferences[record.key].lyrics = true
            XCTAssertTrue(WebWallpaperAccess(defaults: defaults)[record.key].lyrics)
            try writeUTF8("/* https://lrclib.net/api/search */", to: script)
            let changed = try XCTUnwrap(WebServiceManifest.inspect(entry: file, root: root))
            XCTAssertNotEqual(record.key, changed.key)
            XCTAssertFalse(preferences[changed.key].lyrics)
            let link = root.appendingPathComponent("link.html")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            XCTAssertFalse(WebServiceManifest.validEntry(link, root: root))
            XCTAssertNil(WebServiceManifest.inspect(entry: file, root: root))
        }
    }

    func testArtworkAndResponseLimits() throws {
        let cover = try WebMediaArtwork(data: WebFixture.cover)
        XCTAssertTrue(cover.png.hasPrefix("data:image/png;base64,iVBOR"))
        XCTAssertEqual(cover.colors.count, 3)
        XCTAssertThrowsError(try WebMediaArtwork(data: Data("invalid".utf8)))
        XCTAssertEqual(try WebArtworkSource.decodeArtwork(Data("«data tdta00AaFF»\n".utf8)), Data([0, 170, 255]))
        XCTAssertThrowsError(try WebArtworkSource.decodeArtwork(Data("text".utf8)))
        XCTAssertTrue(try WebLyricRecord.filtered(Data("[{}]".utf8), duration: 0).isEmpty)
        XCTAssertThrowsError(try WebLyricRecord.filtered(Data(count: 1_048_577), duration: 0))
        let songs = try WebLyricRecord.filtered(WebFixture.lyrics, duration: 150)
        XCTAssertEqual(songs.first?.lyricsfile, "words")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(songs), as: UTF8.self).contains("ignore"))
    }

    func testExplicitProviderAndWeatherUseOnlyNativeValues() async throws {
        let name = "WebGrantTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let access = WebWallpaperAccess(defaults: defaults)
        let location = WebWeatherLocation(latitude: 12, longitude: 23)
        let manifest = WebServiceManifest(key: "fixture", lyrics: true, weather: true)
        access[manifest.key] = WebServiceGrant(lyrics: true, weather: location)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        let fixture = WebFixture()
        let client = WebServiceClient(download: { try await fixture.load($0) })
        let session = WebWallpaperSession(
            manifest: manifest, entry: URL(fileURLWithPath: "/index.html"),
            view: web, access: access, client: client, reload: {})
        session.start()
        var media = WebMediaIntegrationSnapshot()
        media.playbackState = .playing
        media.title = "Test"
        media.artist = "A+B"
        _ = session.update(media, wantsArt: false)
        var video = media
        video.contentType = "video"
        video.player = .tv
        _ = session.update(video, wantsArt: false)
        do {
            _ = try await session.response(for: "search")
            XCTFail("Video metadata should never trigger a lyrics lookup")
        } catch {}
        video.contentType = "music"
        video.player = .quickTime
        _ = session.update(video, wantsArt: false)
        do {
            _ = try await session.response(for: "get")
            XCTFail("File player metadata should never trigger a lyrics lookup")
        } catch {}
        video.player = .nowPlaying
        video.sourceBundle = "net.imput.helium"
        _ = session.update(video, wantsArt: false)
        do {
            _ = try await session.response(for: "search")
            XCTFail("Browser lyrics need an additional grant")
        } catch {}
        access[manifest.key].nowPlayingLyrics = true
        session.start()
        _ = session.update(video, wantsArt: false)
        let browserMatch = try await session.response(for: "get")
        XCTAssertTrue(browserMatch.contains("words"))
        _ = session.update(media, wantsArt: false)
        session.setProvider("kugou")
        for command in ["search", "get", "https://example.org"] {
            do {
                _ = try await session.response(for: command)
                XCTFail("Unexpected capability")
            } catch {}
        }
        let weather = try await session.response(for: "weather")
        XCTAssertTrue(weather.contains("temperature_2m"))
        session.setProvider("lrclib")
        let first = try await session.response(for: "get")
        XCTAssertTrue(first.contains("words"))
        media.title = "New title"
        _ = session.update(media, wantsArt: false)
        _ = try await session.response(for: "search")
        let requests = await fixture.requests
        XCTAssertEqual(
            requests,
            [
                .lyrics(title: "Test", artist: "A+B"), .weather(location),
                .lyrics(title: "New title", artist: "A+B"),
            ])
        session.stop()
    }

    func testRetryAfterSuppressesFurtherLookupsOnSameService() async throws {
        let client = WebServiceClient { _ in throw WebServiceBackoff(seconds: 90) }
        do {
            _ = try await client.data(for: .lyrics(title: "One", artist: "A"))
            XCTFail("Expected backoff")
        } catch is WebServiceBackoff {}
        do {
            _ = try await client.data(for: .lyrics(title: "Two", artist: "B"))
            XCTFail("Expected throttling")
        } catch let e as URLError { XCTAssertEqual(e.code, .resourceUnavailable) }
    }

    func testStaticImageAndCurrentWeatherStayInsideApprovedScope() async throws {
        let suite = "WebGrantTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await withTemporaryDirectory { root in
            let entry = root.appendingPathComponent("index.html")
            try writeUTF8("""
                <body><img id="photo" src="https://images.unsplash.com/photo-1234567890123-abcdefabcdef?untrusted=1">
                <script>
                window.forecast = fetch('https://api.open-meteo.com/v1/forecast?latitude=0&longitude=0')
                  .then(r=>r.json()).then(j=>j.current.temperature_2m).catch(()=>-1);
                </script></body>
                """, to: entry)
            let access = WebWallpaperAccess(defaults: defaults)
            let manifest = try XCTUnwrap(WebServiceManifest.inspect(entry: entry, root: root))
            let fixture = WebFixture()
            let location = WebWeatherLocation(latitude: 12, longitude: 34)
            access[manifest.key] = WebServiceGrant(weather: location, images: true)
            let renderer = WebWallpaperRenderer(
                entryURL: entry, projectDirectoryURL: root, frameRate: 30, muted: true, userProperties: [:],
                webAccess: access, serviceClient: WebServiceClient(download: { try await fixture.load($0) }))
            defer { renderer.stopAndRelease() }
            let web = renderer.webViewForTesting
            let end = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < end {
                if let ready = try? await web.evaluateJavaScript("document.getElementById('photo')?.naturalWidth===1") as? Bool, ready { break }
                await Task.yield()
            }
            let value = try await web.callAsyncJavaScript("return await window.forecast", arguments: [:], in: nil, contentWorld: .page)
            XCTAssertEqual(value as? Int, 3)
            let requests = await fixture.requests
            XCTAssertEqual(Set(requests), [.weather(location), .image("1234567890123-abcdefabcdef")])
            let image = try await web.evaluateJavaScript("document.getElementById('photo').naturalWidth")
            XCTAssertEqual(image as? Int, 1)
        }
    }

    func testWebKitPermissionsAndNativeMedia() async throws {
        let suite = "WebGrantTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await withTemporaryDirectory { root in
            let entry = root.appendingPathComponent("index.html")
            try writeUTF8(
                """
                <body><script>
                window.state='waiting';
                wallpaperRegisterMediaThumbnailListener(e=>window.cover=e.thumbnail);
                wallpaperRegisterMediaPropertiesListener(async e=>{
                  if(!e.title) return;
                  try {
                    const a=await Promise.all([1,2].map(()=>fetch('https://lrclib.net/api/search?q=pageText').then(r=>r.json())));
                    window.state=a[0][0].trackName;
                  } catch { window.state='offline' }
                });
                </script></body>
                """, to: entry)
            let access = WebWallpaperAccess(defaults: defaults)
            let manifest = try XCTUnwrap(WebServiceManifest.inspect(entry: entry, root: root))
            let fixture = WebFixture()
            let client = WebServiceClient(download: { try await fixture.load($0) })
            let renderer = WebWallpaperRenderer(
                entryURL: entry, projectDirectoryURL: root, frameRate: 30,
                muted: true, userProperties: [:], mediaIntegrationEnabled: true, webAccess: access,
                serviceClient: client,
                mediaSnapshot: {
                    var s = WebMediaIntegrationSnapshot()
                    s.title = "Test"
                    s.artist = "A+B"
                    s.artwork = .spotify(WebFixture.image)
                    s.playbackState = .playing
                    return s
                })
            defer { renderer.stopAndRelease() }
            let web = renderer.webViewForTesting
            @MainActor func check(_ condition: String) async throws {
                let end = ContinuousClock.now + .seconds(5)
                while ContinuousClock.now < end {
                    if let value = try? await web.evaluateJavaScript(condition) as? Bool, value { return }
                    await Task.yield()
                }
                XCTFail("WebKit did not reach \(condition)")
            }
            try await check("window.state==='offline'")
            let blocked = await fixture.requests
            XCTAssertEqual(blocked, [])
            access[manifest.key] = WebServiceGrant(lyrics: true, artwork: true)
            try await check("window.state==='Test' && window.cover?.startsWith('data:image/png;base64,iVBOR')")
            let requests = await fixture.requests
            XCTAssertEqual(Set(requests), [.lyrics(title: "Test", artist: "A+B"), .spotifyCover(WebFixture.image)])
            XCTAssertEqual(requests.count, 2)
            renderer.pause()
            let paused = try await web.callAsyncJavaScript(
                "return await window.webkit.messageHandlers.keiraWebService.postMessage('search').then(()=>false,()=>true)",
                arguments: [:], in: nil, contentWorld: .page)
            XCTAssertEqual(paused as? Bool, true)
            renderer.play()
            access[manifest.key] = WebServiceGrant()
            try await check("window.state==='offline' && window.cover==='data:image/png;base64,'")
            // Replacing the page and then enabling the old grant cannot confer access.
            try writeUTF8("<body><script>window.updated=true</script></body>", to: entry)
            access[manifest.key] = WebServiceGrant(lyrics: true, artwork: true)
            try await check("window.updated===true && !window.webkit.messageHandlers.keiraWebService")
        }
    }
}
