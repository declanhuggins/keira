import JavaScriptCore
import WebKit
import XCTest
@testable import Keira

@MainActor
final class WebWallpaperRendererTests: XCTestCase {
    func testPropertyEventIncludesAuthoredMetadataDefaultsAndOnlyChangedValues() throws {
        try withTemporaryDirectory { directory in
            try writeUTF8(
                #"""
                {
                  "type": "web", "file": "index.html",
                  "general": {
                    "supportsaudioprocessing": true,
                    "properties": {
                      "speed": {"type":"slider","text":"Speed","value":0.5,"min":0,"max":2,"step":0.25,"precision":3,"fraction":true},
                      "layout": {"type":"combo","text":"Layout","value":"0","options":[{"label":"Bars","value":"0"},{"label":"Wave","value":"1"}]},
                      "section": {"type":"group","text":"Background"},
                      "customimage": {"type":"file","value":"/not-a-user-selection.png","fileType":"image"}
                    }
                  }
                }
                """#,
                to: directory.appendingPathComponent("project.json")
            )
            let project = try ProjectParser().parse(directoryURL: directory, mode: .playbackBootstrap)
            XCTAssertTrue(project.supportsAudioResponse)
            var state = WebWallpaperPropertyState(
                properties: project.properties,
                selectableFileIDs: ["customimage"],
                audioProcessingEnabled: false
            )

            let initial = try XCTUnwrap(state.nextEvent(overrides: ["audioprocessing": .bool(true)]))
            XCTAssertEqual(initial["speed"], [
                "type": .string("slider"), "text": .string("Speed"), "value": .number(0.5),
                "min": .number(0), "max": .number(2), "step": .number(0.25),
                "precision": .number(3), "fraction": .bool(true),
            ])
            XCTAssertEqual(initial["layout"]?["value"], .string("0"))
            XCTAssertEqual(initial["layout"]?["options"], .array([
                .object(["label": .string("Bars"), "value": .string("0")]),
                .object(["label": .string("Wave"), "value": .string("1")]),
            ]))
            XCTAssertEqual(initial["audioprocessing"], ["type": .string("bool"), "value": .bool(false)])
            XCTAssertEqual(initial["customimage"]?["value"], .string(""))
            XCTAssertEqual(initial["customimage"]?["fileType"], .string("image"))
            XCTAssertNil(initial["section"])

            let changed = try XCTUnwrap(state.nextEvent(overrides: ["speed": .number(1)]))
            XCTAssertEqual(Set(changed.keys), ["speed"])
            XCTAssertEqual(changed["speed"]?["value"], .number(1))
            XCTAssertEqual(changed["speed"]?["max"], .number(2))
            XCTAssertNil(state.nextEvent(overrides: ["speed": .number(1)]))
            XCTAssertEqual(state.nextEvent(overrides: [:])?["speed"]?["value"], .number(0.5))

            state.resetDelivery()
            XCTAssertEqual(state.nextEvent(overrides: [:]), initial)
        }
    }

    func testExternalFilePropertyUsesNarrowTemporaryReadRoot() throws {
        try withTemporaryDirectory { directory in
            let projectDirectory = directory.appendingPathComponent("project", isDirectory: true)
            try FileManager.default.createDirectory(
                at: projectDirectory,
                withIntermediateDirectories: true
            )
            let entryURL = projectDirectory.appendingPathComponent("index.html")
            try writeUTF8("<html></html>", to: entryURL)
            let selectedFile = directory.appendingPathComponent("selected image.png")
            try Data([0x89, 0x50, 0x4E, 0x47]).write(to: selectedFile)

            let renderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: projectDirectory,
                frameRate: 30,
                muted: true,
                userProperties: ["customimage": .string(selectedFile.path)],
                propertyDefinitions: [WallpaperProperty(id: "customimage", title: "Image", kind: .file)],
                fileLoadHandler: { _, _, _ in }
            )
            let stagedRoot = renderer.projectDirectoryURLForTesting
            let stagedValue = try XCTUnwrap(
                renderer.userPropertiesForTesting["customimage"]?.stringValue
            )

            XCTAssertNotEqual(stagedRoot.standardizedFileURL, projectDirectory.standardizedFileURL)
            XCTAssertTrue(stagedValue.hasPrefix(stagedRoot.path + "/"))
            XCTAssertEqual(URL(fileURLWithPath: stagedValue).lastPathComponent, selectedFile.lastPathComponent)
            renderer.applyUserProperties(["customimage": .string(selectedFile.path), "speed": .number(3)])
            XCTAssertEqual(renderer.userPropertiesForTesting["customimage"], .string(stagedValue))
            renderer.applyUserProperties(["customimage": .string("")])
            XCTAssertEqual(renderer.userPropertiesForTesting["customimage"], .string(""))
            renderer.applyUserProperties([:])
            XCTAssertEqual(renderer.userPropertiesForTesting["customimage"], .string(""))
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagedValue))

            renderer.stopAndRelease()
            XCTAssertFalse(FileManager.default.fileExists(atPath: stagedRoot.deletingLastPathComponent().path))
        }
    }

    func testInitialViewportIsDisplaySizedBeforeNavigationStarts() async throws {
        try await withTemporaryDirectory { directory in
            let entryURL = directory.appendingPathComponent("index.html")
            try writeUTF8("<html></html>", to: entryURL)
            let loadStarted = expectation(description: "navigation started")
            var viewportObservedAtLoad: CGRect?

            let renderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: directory,
                frameRate: 60,
                muted: true,
                userProperties: [:],
                initialViewportSize: CGSize(width: 1_920, height: 1_080),
                fileLoadHandler: { webView, _, _ in
                    viewportObservedAtLoad = webView.bounds
                    loadStarted.fulfill()
                }
            )
            defer { renderer.stopAndRelease() }

            await fulfillment(of: [loadStarted], timeout: 2)
            XCTAssertEqual(
                viewportObservedAtLoad,
                CGRect(x: 0, y: 0, width: 1_920, height: 1_080)
            )
            XCTAssertEqual(renderer.webViewForTesting.bounds, viewportObservedAtLoad)
        }
    }

    func testWebContentIsCoveredUntilFirstPaintAndDuringTeardown() async throws {
        try await withTemporaryDirectory { directory in
            let entryURL = directory.appendingPathComponent("index.html")
            try writeUTF8("<html><body style='background:white'>Ready</body></html>", to: entryURL)
            let renderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: directory,
                frameRate: 60,
                muted: true,
                userProperties: [:],
                initialViewportSize: CGSize(width: 320, height: 180)
            )
            defer { renderer.stopAndRelease() }
            let webView = renderer.webViewForTesting
            let cover = try XCTUnwrap(renderer.view.subviews.last as? NSImageView)
            XCTAssertEqual(cover.frame, webView.frame)
            XCTAssertEqual(cover.layer?.backgroundColor, NSColor.black.cgColor)
            XCTAssertFalse(cover.isHidden)
            renderer.pause()
            renderer.play()
            XCTAssertFalse(cover.isHidden)
            XCTAssertFalse(webView.isHidden, "WebKit must be able to paint behind the cover.")

            for _ in 0 ..< 100 where !cover.isHidden {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(cover.isHidden, "An intentionally white page must still appear.")
            let color = try await webView.evaluateJavaScript("getComputedStyle(document.body).backgroundColor")
            XCTAssertEqual(color as? String, "rgb(255, 255, 255)")

            renderer.webView(webView, didStartProvisionalNavigation: nil)
            XCTAssertFalse(cover.isHidden)
            renderer.webView(webView, didFinish: nil)
            XCTAssertFalse(cover.isHidden, "Finishing navigation can precede the first paint.")
            renderer.stopAndRelease()
            await Task.yield()
            XCTAssertFalse(cover.isHidden)
            XCTAssertNil(cover.image)
        }
    }

    func testInitialNavigationDeadlineReportsFailureWhenWebKitNeverLoads() async throws {
        try await withTemporaryDirectory { directory in
            let entryURL = directory.appendingPathComponent("index.html")
            try writeUTF8("<html><body>never loaded</body></html>", to: entryURL)
            let failureReported = expectation(description: "renderer failure reported")
            var reportedError: Error?

            let renderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: directory,
                frameRate: 30,
                muted: true,
                userProperties: [:],
                systemAudioCaptureEnabled: false,
                initialNavigationTimeout: .milliseconds(20),
                rendererFailureHandler: { error in
                    reportedError = error
                    failureReported.fulfill()
                },
                fileLoadHandler: { _, _, _ in
                    // Simulate a content process that accepts the request but
                    // never commits, finishes, or reports a navigation error.
                }
            )
            defer { renderer.stopAndRelease() }

            await fulfillment(of: [failureReported], timeout: 1)
            guard let reportedError = reportedError as? WallpaperRendererError,
                  case let .webWallpaperFailed(url, reason) = reportedError else {
                return XCTFail("Unexpected error: \(String(describing: reportedError))")
            }
            XCTAssertEqual(url, entryURL)
            XCTAssertTrue(reason.contains("readiness deadline"))
        }
    }

    func testProvisionalAndCommittedNavigationFailuresReportOnlyOnce() throws {
        try withTemporaryDirectory { directory in
            let entryURL = directory.appendingPathComponent("index.html")
            try writeUTF8("<html></html>", to: entryURL)
            var reportedErrors: [Error] = []
            let provisionalRenderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: directory,
                frameRate: 30,
                muted: true,
                userProperties: [:],
                systemAudioCaptureEnabled: false,
                initialNavigationTimeout: .seconds(30),
                rendererFailureHandler: { reportedErrors.append($0) },
                fileLoadHandler: { _, _, _ in }
            )
            let failure = NSError(
                domain: NSURLErrorDomain,
                code: NSURLErrorCannotOpenFile,
                userInfo: [NSLocalizedDescriptionKey: "fixture navigation failed"]
            )

            provisionalRenderer.webView(
                provisionalRenderer.webViewForTesting,
                didFailProvisionalNavigation: nil,
                withError: failure
            )
            provisionalRenderer.webView(
                provisionalRenderer.webViewForTesting,
                didFail: nil,
                withError: failure
            )
            provisionalRenderer.stopAndRelease()

            XCTAssertEqual(reportedErrors.count, 1)
            guard let provisionalError = reportedErrors.first as? WallpaperRendererError,
                  case let .webWallpaperFailed(provisionalURL, provisionalReason) = provisionalError else {
                return XCTFail("Unexpected error: \(String(describing: reportedErrors.first))")
            }
            XCTAssertEqual(provisionalURL, entryURL)
            XCTAssertEqual(provisionalReason, "fixture navigation failed")

            let committedRenderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: directory,
                frameRate: 30,
                muted: true,
                userProperties: [:],
                systemAudioCaptureEnabled: false,
                initialNavigationTimeout: .seconds(30),
                rendererFailureHandler: { reportedErrors.append($0) },
                fileLoadHandler: { _, _, _ in }
            )
            defer { committedRenderer.stopAndRelease() }
            committedRenderer.webView(
                committedRenderer.webViewForTesting,
                didFail: nil,
                withError: failure
            )

            XCTAssertEqual(reportedErrors.count, 2)
            guard let reportedError = reportedErrors.last as? WallpaperRendererError,
                  case let .webWallpaperFailed(url, reason) = reportedError else {
                return XCTFail("Unexpected error: \(String(describing: reportedErrors.last))")
            }
            XCTAssertEqual(url, entryURL)
            XCTAssertEqual(reason, "fixture navigation failed")
        }
    }

    func testContentProcessTerminationAfterReadinessReportsFailure() throws {
        try withTemporaryDirectory { directory in
            let entryURL = directory.appendingPathComponent("index.html")
            try writeUTF8("<html></html>", to: entryURL)
            var reportedError: Error?
            let renderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: directory,
                frameRate: 30,
                muted: true,
                userProperties: [:],
                systemAudioCaptureEnabled: false,
                initialNavigationTimeout: .milliseconds(20),
                rendererFailureHandler: { reportedError = $0 },
                fileLoadHandler: { _, _, _ in }
            )
            defer { renderer.stopAndRelease() }

            renderer.webView(renderer.webViewForTesting, didFinish: nil)
            renderer.webViewWebContentProcessDidTerminate(renderer.webViewForTesting)

            guard let reportedError = reportedError as? WallpaperRendererError,
                  case let .webWallpaperFailed(url, reason) = reportedError else {
                return XCTFail("Unexpected error: \(String(describing: reportedError))")
            }
            XCTAssertEqual(url, entryURL)
            XCTAssertTrue(reason.contains("content process terminated"))
        }
    }

    func testBoundedSnapshotReturnsNilWhenWebKitNeverCallsBack() async {
        let image = await WebWallpaperRenderer.boundedSnapshot(
            before: .milliseconds(20)
        ) { _ in
            // Simulate a wedged WebKit content process that loses its callback.
        }

        XCTAssertNil(image)
    }

    func testBoundedSnapshotIgnoresCallbackAfterDeadline() async {
        var callback: ((NSImage?) -> Void)?
        let image = await WebWallpaperRenderer.boundedSnapshot(
            before: .milliseconds(20)
        ) { callback = $0 }

        XCTAssertNil(image)
        callback?(NSImage(size: NSSize(width: 1, height: 1)))
    }

    func testBoundedSnapshotReturnsNilPromptlyWhenCancelled() async {
        let task = Task { @MainActor in
            await WebWallpaperRenderer.boundedSnapshot(before: .seconds(30)) { _ in }
        }
        await Task.yield()

        task.cancel()

        let image = await task.value
        XCTAssertNil(image)
    }

    func testForwardedDesktopClickActivatesPageAndPageAudioBridgeTracksDetachedMedia() async throws {
        try await withTemporaryDirectory { directory in
            let entryURL = directory.appendingPathComponent("index.html")
            try writeUTF8(
                """
                <html><style>html,body,button{width:100%;height:100%;margin:0}</style>
                <body><button id="target">Play</button><script>
                window.detachedAudio = new Audio();
                target.addEventListener('click', () => {
                  document.body.dataset.clicks = String(Number(document.body.dataset.clicks || 0) + 1);
                });
                wallpaperRegisterAudioListener(values => {
                  document.body.dataset.audioBins = String(values.length);
                });
                </script></body></html>
                """,
                to: entryURL
            )

            let renderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: directory,
                frameRate: 30,
                muted: true,
                userProperties: [:],
                systemAudioCaptureEnabled: false
            )
            defer { renderer.stopAndRelease() }
            renderer.view.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
            renderer.view.layoutSubtreeIfNeeded()
            let webView = renderer.webViewForTesting

            for _ in 0 ..< 150 {
                if let state = try? await webView.evaluateJavaScript(
                    "document.readyState + ':' + Boolean(window.detachedAudio)"
                ) as? String,
                   state == "complete:true" {
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }

            let event = DesktopPointerEvent(
                phase: .leftDown,
                normalizedLocation: CGPoint(x: 0.5, y: 0.5),
                clickCount: 1,
                modifiers: []
            )
            renderer.handleDesktopPointerEvent(event)
            renderer.handleDesktopPointerEvent(
                DesktopPointerEvent(
                    phase: .leftUp,
                    normalizedLocation: event.normalizedLocation,
                    clickCount: 1,
                    modifiers: []
                )
            )

            var result: String?
            for _ in 0 ..< 150 {
                result = try? await webView.evaluateJavaScript(
                    "[document.body.dataset.clicks || '', document.body.dataset.audioBins || '', String(window.detachedAudio.muted), window.__keiraSystemAudioMode || ''].join(',')"
                ) as? String
                if result == "1,128,true,page-fallback" { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(result, "1,128,true,page-fallback")
        }
    }

    func testLocalPageLoadsWithWebRTCEntryPointsDisabled() async throws {
        try await withTemporaryDirectory { directory in
            let entryURL = directory.appendingPathComponent("index.html")
            try writeUTF8(
                """
                <html><head><style>code { font-family: Georgia; }</style></head>
                <body id="keira-test">isolated<pre>00000000</pre><code>example</code><script>
                window.localFacesAtLayout = Array.from(document.fonts, face => face.family);
                window.numeralWidths = ['condensed', 'normal'].map(stretch => {
                  const probe = document.createElement('span');
                  probe.style.cssText = 'position:absolute;white-space:nowrap;font:700 80px/1 Bahnschrift';
                  probe.style.fontStretch = stretch;
                  probe.textContent = '0231:456789';
                  document.body.append(probe);
                  const width = probe.offsetWidth;
                  probe.remove();
                  return width;
                });
                window.wallpaperPropertyListener = {
                  setPaused(value) { document.body.dataset.paused = String(value); }
                };
                </script></body></html>
                """,
                to: entryURL
            )

            let renderer = WebWallpaperRenderer(
                entryURL: entryURL,
                projectDirectoryURL: directory,
                frameRate: 30,
                muted: true,
                userProperties: [:]
            )
            defer { renderer.stopAndRelease() }
            let webView = renderer.webViewForTesting
            let userScripts = webView.configuration.userContentController.userScripts
            XCTAssertEqual(userScripts.count, 3)
            XCTAssertEqual(userScripts[0].source, WebWallpaperRenderer.networkIsolationScript)
            XCTAssertTrue(userScripts[1].source.contains("__keiraAnimationFrameController"))
            XCTAssertTrue(userScripts[2].source.contains("wallpaperRegisterAudioListener"))
            XCTAssertTrue(userScripts[2].source.contains("wallpaperRegisterMediaStatusListener"))
            XCTAssertTrue(userScripts[2].source.contains("wallpaperRegisterMediaPropertiesListener"))
            XCTAssertTrue(userScripts[2].source.contains("wallpaperRegisterMediaThumbnailListener"))
            XCTAssertTrue(userScripts[2].source.contains("wallpaperRegisterMediaPlaybackListener"))
            XCTAssertTrue(userScripts[2].source.contains("wallpaperRegisterMediaTimelineListener"))
            XCTAssertTrue(userScripts.allSatisfy { $0.injectionTime == .atDocumentStart })
            renderer.pause()

            var ready = false
            for _ in 0 ..< 100 {
                if webView.url?.standardizedFileURL == entryURL.standardizedFileURL,
                   let state = try? await webView.evaluateJavaScript(
                       "document.readyState + ':' + (document.body?.id ?? '')"
                   ) as? String,
                   state == "complete:keira-test" {
                    ready = true
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }

            XCTAssertTrue(ready, "The isolated local page did not finish loading.")
            let codeFonts = try await webView.evaluateJavaScript(
                "['pre','code'].map(tag => getComputedStyle(document.querySelector(tag)).fontFamily)"
            ) as? [String]
            XCTAssertTrue(codeFonts?.first?.contains("KeiraMonoFallback") == true)
            XCTAssertEqual(codeFonts?.last, "Georgia")
            let faces = try await webView.evaluateJavaScript("window.localFacesAtLayout") as? [String]
            XCTAssertTrue(faces?.contains("Bahnschrift") == true)
            XCTAssertTrue(faces?.contains("Consolas") == true)
            let measurements = try await webView.evaluateJavaScript("window.numeralWidths") as? [Int]
            let widths = try XCTUnwrap(measurements)
            XCTAssertEqual(widths.count, 2)
            if let condensed = widths.first, let normal = widths.last {
                XCTAssertGreaterThan(condensed, 0)
                XCTAssertLessThan(condensed, normal)
            }
            if NSFont(name: "HelveticaNeue-CondensedBold", size: 80) != nil,
               NSFont(name: "Bahnschrift", size: 80) == nil {
                // Measure in a DOM line box. Canvas font shorthand can
                // ignore the condensed stretch requested by the page.
                let gap = try await webView.evaluateJavaScript("""
                    (() => {
                      const span = document.createElement('span');
                      span.style.cssText = 'position:absolute;white-space:nowrap;font:700 80px/1 Bahnschrift';
                      span.style.fontStretch = 'condensed';
                      span.textContent = '00:00';
                      document.body.append(span);
                      const actual = span.getBoundingClientRect().width;
                      span.style.fontFamily = '"Helvetica Neue"';
                      span.style.fontSize = '75.2px';
                      const expected = span.getBoundingClientRect().width;
                      span.remove();
                      return Math.abs(actual - expected);
                    })()
                    """) as? Double
                XCTAssertLessThan(try XCTUnwrap(gap), 2)
            }
            let result = try await webView.evaluateJavaScript(
                "[globalThis.__keiraNetworkIsolation, typeof RTCPeerConnection, typeof webkitRTCPeerConnection, typeof WebTransport, typeof Worker, typeof SharedWorker, globalThis.__keiraAnimationFrameController?.framesPerSecond].join(',')"
            ) as? String
            XCTAssertEqual(result, "active,undefined,undefined,undefined,undefined,undefined,30")
            let paused = try await webView.evaluateJavaScript("document.body.dataset.paused") as? String
            XCTAssertEqual(paused, "true")

            for _ in 0 ..< 100 where !renderer.isShowingFrozenFrame {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(renderer.isShowingFrozenFrame)
            XCTAssertTrue(webView.isHidden)
        }
    }

    func testDeferredPropertyListenerReceivesLatestStateAndSubsequentChangesOnly() async throws {
        try await withTemporaryDirectory { directory in
            let entry = directory.appendingPathComponent("index.html")
            try writeUTF8("<html><body>Deferred property listener</body></html>", to: entry)
            let renderer = WebWallpaperRenderer(
                entryURL: entry,
                projectDirectoryURL: directory,
                frameRate: 30,
                muted: true,
                userProperties: [:],
                propertyDefinitions: [
                    WallpaperProperty(id: "speed", title: "Speed", kind: .slider, value: .number(1), minimum: 0, maximum: 10),
                    WallpaperProperty(id: "theme", title: "Theme", kind: .text, value: .string("default")),
                ],
                initialViewportSize: CGSize(width: 256, height: 128)
            )
            defer { renderer.stopAndRelease() }
            renderer.pause()
            for _ in 0 ..< 100 where !renderer.isShowingFrozenFrame {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(renderer.isShowingFrozenFrame, "The page must finish loading before attaching the listener.")

            renderer.applyUserProperties(["speed": .number(3)])
            renderer.applyUserProperties(["speed": .number(4)])
            let view = renderer.webViewForTesting
            _ = try await view.evaluateJavaScript("""
                window.received = [];
                window.listener = {
                    applyGeneralProperties(value) { received.push('fps:' + value.fps); },
                    applyUserProperties(value) {
                        received.push(Object.keys(value).sort().join(',') + ':' + value.speed.value);
                        window.wallpaperPropertyListener = this;
                    },
                    setPaused(value) { received.push('paused:' + value); }
                };
                window.wallpaperPropertyListener = listener;
                void 0;
                """)
            let initial = try await view.evaluateJavaScript("received.join('|')") as? String
            XCTAssertEqual(initial, "fps:30|speed,theme:4|paused:true")

            _ = try await view.evaluateJavaScript("window.wallpaperPropertyListener = {...listener}; void 0;")
            let replaced = try await view.evaluateJavaScript("received.join('|')") as? String
            XCTAssertEqual(replaced, initial)

            renderer.applyUserProperties(["speed": .number(6)])
            renderer.play()
            let changed = try await view.evaluateJavaScript("received.join('|')") as? String
            XCTAssertEqual(changed, "fps:30|speed,theme:4|paused:true|speed:6|paused:false")
        }
    }

    func testMediaSnapshotUsesWallpaperEngineListenerShape() throws {
        var snapshot = WebMediaIntegrationSnapshot()
        snapshot.title = "Test Track"
        snapshot.artist = "Test Artist"
        snapshot.albumTitle = "Test Album"
        snapshot.playbackState = .playing
        snapshot.position = 12.5
        snapshot.duration = 180

        let payload = try XCTUnwrap(snapshot.javascriptPayload)
        let data = try XCTUnwrap(payload.data(using: .utf8))
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let properties = try XCTUnwrap(object["properties"] as? [String: Any])
        let thumbnail = try XCTUnwrap(object["thumbnail"] as? [String: Any])
        let playback = try XCTUnwrap(object["playback"] as? [String: Any])
        let timeline = try XCTUnwrap(object["timeline"] as? [String: Any])

        XCTAssertEqual(properties["title"] as? String, "Test Track")
        XCTAssertEqual(properties["artist"] as? String, "Test Artist")
        XCTAssertEqual(properties["albumTitle"] as? String, "Test Album")
        XCTAssertEqual(thumbnail["thumbnail"] as? String, "data:image/png;base64,")
        XCTAssertEqual(thumbnail["primaryColor"] as? String, "#000000")
        XCTAssertEqual(thumbnail["highContrastColor"] as? String, "#000000")
        XCTAssertEqual(playback["state"] as? Int, 1)
        XCTAssertEqual(timeline["position"] as? Double, 12.5)
        XCTAssertEqual(timeline["duration"] as? Double, 180)
    }

    func testMutedPageAnalyserSilencesOutputBeforeAndAfterPlayback() throws {
        let context = try makeBootstrapContext(mediaSetup: """
            globalThis.AudioContext = class {
              createAnalyser() { return {connect() {}, frequencyBinCount: 64}; }
              createGain() { return globalThis.output = {connect() {}, gain: {value: 1}}; }
              addEventListener() {}
              createMediaElementSource() { return {connect() {}}; }
            };
            globalThis.Audio = class { constructor() { this.paused = true; } addEventListener() {} };
            """)
        try evaluate("""
            __keiraPageAudio.setMuted(true);
            wallpaperRegisterAudioListener(() => {});
            __keiraSetNativeAudioAvailable(false);
            new Audio();
            """, in: context)
        XCTAssertEqual(try number("output.gain.value", in: context), 0)
        try evaluate("__keiraPageAudio.setMuted(false);", in: context)
        XCTAssertEqual(try number("output.gain.value", in: context), 1)
        try evaluate("__keiraPageAudio.setMuted(true);", in: context)
        XCTAssertEqual(try number("output.gain.value", in: context), 0)
    }

    func testMasterMuteDoesNotUnmuteEditorVideoTextures() throws {
        let context = try makeBootstrapContext(mediaSetup: """
            globalThis.HTMLMediaElement = class {
              constructor() { this.paused = true; this.src = 'data:video/mp4;base64,'; }
              get muted() { return this.silent; }
              set muted(value) { this.silent = Boolean(value); }
              play() { this.paused = false; return Promise.resolve(); }
              pause() { this.paused = true; }
            };
            """)
        try evaluate("""
            globalThis.clip = new HTMLMediaElement();
            clip.muted = true;
            clip.play();
            __keiraPageAudio.setMuted(true);
            __keiraPageAudio.setMuted(false);
            """, in: context)
        XCTAssertEqual(try string("String(clip.muted)", in: context), "true")
        try evaluate("__keiraPageAudio.setMuted(true); clip.muted = false;", in: context)
        XCTAssertEqual(try string("String(clip.muted)", in: context), "true")
        try evaluate("__keiraPageAudio.setMuted(false);", in: context)
        XCTAssertEqual(try string("String(clip.muted)", in: context), "false")
    }

    func testDetachedPlayerRetriesOnceAndKeepsAuthoredVolume() throws {
        let context = try makeBootstrapContext(mediaSetup: """
            globalThis.HTMLMediaElement = class {
              constructor() { this.paused = true; this.src = 'song.flac'; this.calls = 0; this.gain = 1; }
              set volume(value) { this.gain = value; }
              get volume() { return this.gain; }
              play() {
                this.calls++;
                if (this.calls === 1) return Promise.reject({name: 'NotAllowedError'});
                this.paused = false;
                return Promise.resolve();
              }
              pause() { this.paused = true; }
            };
            globalThis.Audio = HTMLMediaElement;
            globalThis.DOMException = Error;
            """)
        try evaluate("""
            globalThis.song = new Audio();
            song.volume = 0.2;
            song.play().catch(() => {});
            """, in: context)
        XCTAssertEqual(try string("JSON.stringify(__messages)", in: context), #"[{"command":"retryPlayback"}]"#)
        try evaluate("""
            __keiraPageAudio.setVolume(0.5);
            __keiraPageAudio.setMuted(true);
            __keiraPageAudio.setPaused(true);
            __keiraPageAudio.retryPlayback();
            """, in: context)
        XCTAssertEqual(try number("song.calls", in: context), 1)
        XCTAssertEqual(try number("song.gain", in: context), 0.1, accuracy: 0.001)
        XCTAssertEqual(try string("String(song.muted)", in: context), "true")
        try evaluate("""
            __keiraPageAudio.setPaused(false);
            __keiraPageAudio.retryPlayback();
            song.volume = 0.3;
            """, in: context)
        XCTAssertEqual(try number("song.calls", in: context), 2)
        XCTAssertEqual(try number("song.gain", in: context), 0.15, accuracy: 0.001)
        XCTAssertEqual(try number("song.volume", in: context), 0.3, accuracy: 0.001)

        try evaluate("""
            globalThis.cancelled = new Audio();
            globalThis.changed = new Audio();
            cancelled.play().catch(() => {});
            changed.play().catch(() => {});
            """, in: context)
        try evaluate("""
            cancelled.pause();
            changed.src = 'another.mp3';
            __keiraPageAudio.retryPlayback();
            """, in: context)
        XCTAssertEqual(try number("cancelled.calls + changed.calls", in: context), 2)
    }

    func testAudioBridgeWaitsForNativeReadinessAndIdlesWithoutPlayingPageAudio() throws {
        let context = try makeBootstrapContext()
        try evaluate(
            """
            globalThis.__events = [];
            wallpaperRegisterAudioListener(bins => __events.push(bins.length));
            """,
            in: context
        )
        XCTAssertEqual(try string("JSON.stringify(__messages)", in: context), #"[{"command":"register"}]"#)
        XCTAssertEqual(try number("__events.length", in: context), 0)

        try evaluate("__keiraSetNativeAudioAvailable(false);", in: context)
        XCTAssertEqual(try string("JSON.stringify(__events)", in: context), "[128]")
        XCTAssertEqual(try number("__nativeFrames.size + __timers.size", in: context), 0)

        try evaluate(
            """
            __keiraPageAudio.setPaused(true);
            __keiraDeliverSystemAudio(new Array(128).fill(0.25));
            __keiraPageAudio.setPaused(false);
            __keiraDeliverSystemAudio(new Array(128).fill(0.25));
            """,
            in: context
        )
        XCTAssertEqual(try string("JSON.stringify(__events)", in: context), "[128,128]")
    }

    func testReplacingMediaListenerReceivesCurrentState() throws {
        let context = try makeBootstrapContext()
        try evaluate(
            """
            globalThis.__received = [];
            const snapshot = { properties: { title: 'Track' } };
            wallpaperRegisterMediaPropertiesListener(event => __received.push('first:' + event.title));
            __keiraDeliverMediaSnapshot(snapshot);
            __keiraDeliverMediaSnapshot(snapshot);
            wallpaperRegisterMediaPropertiesListener(event => __received.push('next:' + event.title));
            __keiraDeliverMediaSnapshot(snapshot);
            """,
            in: context
        )
        XCTAssertEqual(try string("JSON.stringify(__received)", in: context), #"["first:Track","next:Track"]"#)
    }

    func testFrameRateLimiterEnforcesEverySupportedRateWithoutDisplayRefreshPolling() throws {
        for framesPerSecond in PlaybackFrameRate.allCases.map(\.framesPerSecond) {
            let context = try makeAnimationFrameContext(frameRate: framesPerSecond)
            XCTAssertEqual(
                try number("__keiraAnimationFrameController.framesPerSecond", in: context),
                Double(framesPerSecond)
            )

            let frameInterval = 1000 / Double(framesPerSecond)
            try evaluate(
                "globalThis.__deliveries = 0; requestAnimationFrame(() => {}); __runNextNativeFrame(100); requestAnimationFrame(() => { __deliveries += 1; });",
                in: context
            )

            XCTAssertEqual(try number("__nativeFrames.size", in: context), 0)
            XCTAssertEqual(try number("__timers.size", in: context), 1)
            XCTAssertEqual(
                try number("__nextTimerDelay()", in: context),
                frameInterval - min(4, frameInterval / 4),
                accuracy: 0.001
            )

            try evaluate(
                "__runNextTimer(); __runNextNativeFrame(\(100 + frameInterval - 1));",
                in: context
            )
            XCTAssertEqual(try number("__deliveries", in: context), 0)
            XCTAssertEqual(try number("__nativeFrames.size", in: context), 1)

            try evaluate("__runNextNativeFrame(\(100 + frameInterval));", in: context)
            XCTAssertEqual(try number("__deliveries", in: context), 1)
        }
    }

    func testFrameRateLimiterPreservesCancellationAndDefersNewCallbacks() throws {
        let context = try makeAnimationFrameContext(frameRate: 30)
        try evaluate(
            """
            globalThis.__events = [];
            const first = requestAnimationFrame((timestamp) => {
              __events.push(`first:${timestamp}`);
              cancelAnimationFrame(second);
              requestAnimationFrame((nextTimestamp) => __events.push(`next:${nextTimestamp}`));
            });
            const second = requestAnimationFrame((timestamp) => __events.push(`second:${timestamp}`));
            const cancelled = requestAnimationFrame((timestamp) => __events.push(`cancelled:${timestamp}`));
            cancelAnimationFrame(cancelled);
            """,
            in: context
        )

        XCTAssertEqual(try number("__nativeFrames.size", in: context), 1)
        try evaluate("__runNextNativeFrame(100);", in: context)
        XCTAssertEqual(try string("JSON.stringify(__events)", in: context), #"["first:100"]"#)
        XCTAssertEqual(try number("__nativeFrames.size", in: context), 0)
        XCTAssertEqual(try number("__timers.size", in: context), 1)

        try evaluate("__runNextTimer(); __runNextNativeFrame(134);", in: context)
        XCTAssertEqual(
            try string("JSON.stringify(__events)", in: context),
            #"["first:100","next:134"]"#
        )
    }

    func testRoundedWebFrameTimesKeepCadenceWithoutExceedingCap() throws {
        let context = try makeAnimationFrameContext(frameRate: 30)
        try evaluate(
            """
            globalThis.__events = [];
            function step(t) { __events.push(t); requestAnimationFrame(step); }
            requestAnimationFrame(step);
            __runNextNativeFrame(100);
            __runNextTimer(); __runNextNativeFrame(133);
            __runNextTimer(); __runNextNativeFrame(166);
            __runNextTimer(); __runNextNativeFrame(199);
            __runNextNativeFrame(200);
            __runNextTimer(); __runNextNativeFrame(350);
            """,
            in: context
        )
        XCTAssertEqual(try string("JSON.stringify(__events)", in: context), "[100,133,166,200,350]")
    }

    func testWebBackingScaleLimitsAdvertisedCanvasPixelRatioWithoutChangingViewport() throws {
        let context = try makeAnimationFrameContext(frameRate: 30, contentScale: 1.25)
        XCTAssertEqual(try number("devicePixelRatio", in: context), 1.25)
        XCTAssertEqual(try number("innerWidth", in: context), 1440)
        try evaluate("__displayPixelRatio = 1;", in: context)
        XCTAssertEqual(try number("devicePixelRatio", in: context), 1)
    }

    func testPausedLimiterCancelsWakeupsButKeepsPendingCallbackForResume() throws {
        let context = try makeAnimationFrameContext(frameRate: 30)
        try evaluate(
            """
            globalThis.__events = [];
            requestAnimationFrame((timestamp) => __events.push(`resumed:${timestamp}`));
            __keiraAnimationFrameController.setPaused(true);
            """,
            in: context
        )

        XCTAssertEqual(try number("__nativeFrames.size", in: context), 0)
        XCTAssertEqual(try number("__timers.size", in: context), 0)
        XCTAssertEqual(try number("__cancelledNativeFrames.length", in: context), 1)

        try evaluate(
            "__keiraAnimationFrameController.setPaused(false); __runNextNativeFrame(50);",
            in: context
        )
        XCTAssertEqual(try string("JSON.stringify(__events)", in: context), #"["resumed:50"]"#)

        try evaluate(
            """
            globalThis.__deferredHandle = requestAnimationFrame(
              (timestamp) => __events.push(`cancelled:${timestamp}`)
            );
            __keiraAnimationFrameController.setPaused(true);
            cancelAnimationFrame(__deferredHandle);
            __keiraAnimationFrameController.setPaused(false);
            """,
            in: context
        )
        XCTAssertEqual(try number("__timers.size", in: context), 0)
        XCTAssertEqual(try number("__nativeFrames.size", in: context), 0)
        XCTAssertEqual(try string("JSON.stringify(__events)", in: context), #"["resumed:50"]"#)
    }

    private func makeBootstrapContext(mediaSetup: String = "") throws -> JSContext {
        let context = try makeAnimationFrameContext(frameRate: 30)
        try evaluate(
            """
            globalThis.window = globalThis;
            globalThis.top = globalThis;
            globalThis.document = {
              readyState: 'loading', querySelectorAll() { return []; }, addEventListener() {}
            };
            globalThis.__messages = [];
            globalThis.webkit = { messageHandlers: {
              keiraAudioRegistration: { postMessage: message => __messages.push(message) }
            } };
            """,
            in: context
        )
        if !mediaSetup.isEmpty { try evaluate(mediaSetup, in: context) }
        try evaluate(WebWallpaperRenderer.bootstrapScript, in: context)
        return context
    }

    private func makeAnimationFrameContext(frameRate: Int, contentScale: CGFloat? = nil) throws -> JSContext {
        guard let context = JSContext() else {
            throw JavaScriptTestError("JavaScriptCore did not create a context.")
        }
        try evaluate(
            #"""
            globalThis.__now = 0;
            globalThis.__nextNativeFrameHandle = 100;
            globalThis.__nextTimerHandle = 200;
            globalThis.__nativeFrames = new Map();
            globalThis.__timers = new Map();
            globalThis.__cancelledNativeFrames = [];
            globalThis.__clearedTimers = [];
            globalThis.innerWidth = 1440;
            globalThis.__displayPixelRatio = 2;
            Object.defineProperty(globalThis, 'devicePixelRatio', {
              configurable: true, get: () => __displayPixelRatio
            });
            globalThis.performance = { now: () => __now };
            globalThis.requestAnimationFrame = (callback) => {
              const handle = __nextNativeFrameHandle++;
              __nativeFrames.set(handle, callback);
              return handle;
            };
            globalThis.cancelAnimationFrame = (handle) => {
              __cancelledNativeFrames.push(handle);
              __nativeFrames.delete(handle);
            };
            globalThis.setTimeout = (callback, delay) => {
              const handle = __nextTimerHandle++;
              __timers.set(handle, { callback, delay });
              return handle;
            };
            globalThis.clearTimeout = (handle) => {
              __clearedTimers.push(handle);
              __timers.delete(handle);
            };
            globalThis.__runNextNativeFrame = (timestamp) => {
              const next = __nativeFrames.entries().next();
              if (next.done) return false;
              __nativeFrames.delete(next.value[0]);
              __now = timestamp;
              next.value[1](timestamp);
              return true;
            };
            globalThis.__nextTimerDelay = () => {
              const next = __timers.values().next();
              return next.done ? null : next.value.delay;
            };
            globalThis.__runNextTimer = () => {
              const next = __timers.entries().next();
              if (next.done) return false;
              __timers.delete(next.value[0]);
              __now += next.value[1].delay;
              next.value[1].callback();
              return true;
            };
            """#,
            in: context
        )
        try evaluate(
            WebWallpaperRenderer.frameRateLimiterScript(frameRate: frameRate, contentScale: contentScale),
            in: context
        )
        return context
    }

    @discardableResult
    private func evaluate(_ script: String, in context: JSContext) throws -> JSValue {
        context.exception = nil
        guard let value = context.evaluateScript(script), context.exception == nil else {
            throw JavaScriptTestError(context.exception?.toString() ?? "JavaScript evaluation failed.")
        }
        return value
    }

    private func number(_ expression: String, in context: JSContext) throws -> Double {
        try evaluate(expression, in: context).toDouble()
    }

    private func string(_ expression: String, in context: JSContext) throws -> String {
        guard let value = try evaluate(expression, in: context).toString() else {
            throw JavaScriptTestError("JavaScript expression did not return a string: \(expression)")
        }
        return value
    }
}

private struct JavaScriptTestError: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}
