import WebKit
import XCTest
@testable import Keira

@MainActor
final class EditorWebMediaTests: XCTestCase {
    func testSpectrumAndMediaOptionsValidateAndRoundTrip() throws {
        try withTemporaryDirectory { root in
            var spectrum = EditorLayer.make(.spectrum)
            spectrum.visualization.style = .radial
            spectrum.visualization.channel = .right
            spectrum.bindings = [.init(field: .style), .init(field: .bars), .init(field: .gain)]
            var caption = EditorLayer.make(.nowPlaying)
            caption.trackInformation = .albumTitle
            caption.text = "No album"
            caption.bindings = [.init(field: .mediaField)]
            let project = EditorProject(scene: EditorScene(layers: [spectrum, caption]))
            let directory = try EditorFiles.export(project, preview: nil, into: root)
            let wallpaper = try ProjectParser().parse(directoryURL: directory)
            XCTAssertTrue(wallpaper.supportsAudioResponse)
            XCTAssertEqual(wallpaper.properties.map(\.kind), [.slider, .combo, .slider, .slider, .combo])
            XCTAssertEqual(wallpaper.properties[2].sliderStep, 1)
            XCTAssertEqual(wallpaper.properties[4].options.map(\.label), EditorMediaField.allCases.map(\.label))
            XCTAssertEqual(try EditorFiles.load(directory.appendingPathComponent("Source.keira")), project)
            let textOnly = try EditorFiles.export(project.draft(for: caption.id), preview: nil, into: root)
            XCTAssertFalse(try ProjectParser().parse(directoryURL: textOnly).supportsAudioResponse)

            spectrum.visualization.bars = 65
            XCTAssertFalse(spectrum.isValid)
            spectrum.visualization = EditorSpectrum(gain: .infinity)
            XCTAssertFalse(spectrum.isValid)
            spectrum.visualization = EditorSpectrum(gap: -1)
            XCTAssertFalse(spectrum.isValid)
            spectrum.visualization = EditorSpectrum(smoothing: 1)
            XCTAssertFalse(spectrum.isValid)
            caption.mediaField = nil
            XCTAssertFalse(caption.isValid)
        }
    }

    /// Install synthetic host callbacks before page load. No Web renderer,
    /// audio capture, Apple events, or user media data are involved.
    private func player(_ project: EditorProject? = nil) async throws -> WKWebView {
        let hooks = """
        window.wallpaperRegisterAudioListener = f => window.sample = f;
        window.wallpaperRegisterMediaStatusListener = f => window.mediaStatus = f;
        window.wallpaperRegisterMediaPropertiesListener = f => window.track = f;
        window.wallpaperRegisterMediaPlaybackListener = f => window.playback = f;
        window.wallpaperRegisterMediaThumbnailListener = f => window.artwork = f;
        window.imageLoads = 0;
        const NativeImage = window.Image;
        window.Image = function() { window.imageLoads++; return new NativeImage(); };
        window.captions = [];
        const drawText = CanvasRenderingContext2D.prototype.fillText;
        CanvasRenderingContext2D.prototype.fillText = function(...args) {
            window.captions.push(args[0]);
            drawText.apply(this, args);
        };
        window.red = () => {
            const c = document.querySelector('#scene');
            return c.getContext('2d').getImageData(c.width/2, c.height/2, 1, 1).data[0];
        };
        """
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(source: hooks, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 180), configuration: config)
        view.loadHTMLString(try EditorPlayer.html(project), baseURL: nil)
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        repeat {
            if try await view.evaluateJavaScript("Boolean(window.keiraEditor || window.wallpaperPropertyListener)") as? Bool == true {
                return view
            }
            await Task.yield()
        } while ContinuousClock.now < deadline
        throw EditorFailure("The test player did not load.")
    }

    func testMediaEventsAndFallbackText() async throws {
        var layers = [EditorMediaField.title, .artist, .albumTitle, .titleAndArtist].map { field in
            var layer = EditorLayer.make(.nowPlaying)
            layer.trackInformation = field
            layer.text = "Idle"
            return layer
        }
        layers.reverse()
        let view = try await player(EditorProject(scene: EditorScene(layers: layers)))
        defer { view.stopLoading() }
        let output = try await view.evaluateJavaScript("""
        (() => {
          if(window.sample) return [];
          window.captions = [];
          window.track({title:'Sunrise',artist:'Example',albumTitle:'First Album'});
          window.playback({state:0});
          window.playback({state:2});
          window.mediaStatus({enabled:false});
          return window.captions;
        })()
        """)
        let active = ["Sunrise", "Example", "First Album", "Sunrise — Example"]
        let idle = Array(repeating: "Idle", count: 4)
        XCTAssertEqual(output as? [String], active + idle + active + idle)
    }

    func testSpectrumRespondsToRightChannelAndHonorsDisabledOrPausedHost() async throws {
        try await requireEditorCanvas()
        var layer = EditorLayer.make(.spectrum)
        layer.color = 0xFF0000
        layer.visualization = EditorSpectrum(channel: .right, bars: 5, gap: 0, smoothing: 0)
        layer.bindings = [.init(field: .channel)]
        let project = EditorProject(scene: EditorScene(background: 0, layers: [layer]))
        let key = project.scene.webControls[0].id
        let view = try await player(project)
        defer { view.stopLoading() }
        let result = try await view.evaluateJavaScript("""
        (() => {
          if(window.track) return [];
          const api=window.wallpaperPropertyListener, bins=Array(128).fill(0);
          const read = () => { window.sample(bins); api.applyUserProperties({}); return window.red(); };
          const output=[];
          bins.fill(1,0,64); output.push(read());
          api.applyUserProperties({\(key):{value:'left'}}); output.push(read());
          api.applyUserProperties({\(key):{value:'right'}}); output.push(read());
          bins.fill(1,64); output.push(read());
          api.applyUserProperties({audioprocessing:{value:false}}); output.push(read());
          api.applyUserProperties({audioprocessing:{value:true}}); output.push(read());
          api.setPaused(true); output.push(read());
          api.setPaused(false); output.push(read());
          return output;
        })()
        """)
        XCTAssertEqual(result as? [Int], [0, 255, 0, 255, 0, 255, 0, 255])
    }

    func testAlbumArtRequiresEnabledStatusAndRejectsRemoteOversizedAndStaleImages() async throws {
        try await requireEditorCanvas()
        var cover = EditorLayer.make(.nowPlaying)
        cover.trackInformation = .albumArt
        let project = EditorProject(scene: EditorScene(background: 0x0000FF, layers: [cover]))
        let view = try await player(project)
        defer { view.stopLoading() }
        let start = try await view.evaluateJavaScript("""
        (() => {
            if(window.artwork) return false;
            window.mediaStatus({enabled:true});
            if(!window.artwork) return false;
            window.artwork({thumbnail:'https://invalid.example/cover.png'});
            window.artwork({thumbnail:'file:///tmp/cover.png'});
            window.artwork({thumbnail:'data:image/svg+xml;base64,PHN2Zy8+'});
            window.artwork({thumbnail:'data:image/png;base64,'+'A'.repeat(2800000)});
            const c=document.createElement('canvas');
            c.width=2049; c.height=2;
            window.artwork({thumbnail:c.toDataURL()});
            if(window.imageLoads!==0) return false;
            c.width=c.height=8;
            const ctx=c.getContext('2d');
            ctx.fillStyle='#ff0000'; ctx.fillRect(0,0,8,8);
            window.coverURI=c.toDataURL();
            window.artwork({thumbnail:window.coverURI});
            return window.imageLoads===1;
        })()
        """)
        XCTAssertEqual(start as? Bool, true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var red = 0
        repeat {
            red = try await view.evaluateJavaScript("window.red()") as? Int ?? 0
            if red == 255 { break }
            await Task.yield()
        } while ContinuousClock.now < deadline
        XCTAssertEqual(red, 255)
        let stopped = try await view.evaluateJavaScript("""
        (() => {
            const callback=window.artwork;
            window.mediaStatus({enabled:false});
            callback({thumbnail:window.coverURI});
            return !window.artwork && window.red()===0 && window.imageLoads===1;
        })()
        """)
        XCTAssertEqual(stopped as? Bool, true)
    }

    func testEditorAlbumArtIsSyntheticAndUsesNoHostListener() async throws {
        try await requireEditorCanvas()
        let view = try await player()
        defer { view.stopLoading() }
        var layer = EditorLayer.make(.nowPlaying)
        layer.trackInformation = .albumArt
        let scene = EditorScene(background: 0, layers: [layer])
        let json = String(decoding: try JSONEncoder().encode(scene), as: UTF8.self)
        let result = try await view.callAsyncJavaScript("""
        window.keiraEditor.update(JSON.parse(scene),{},null,0,false,false);
        return !window.artwork && !window.mediaStatus && window.imageLoads===0 && window.red()>100;
        """, arguments: ["scene": json], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? Bool, true)
    }

    func testEditorUsesSyntheticMediaAndNeverRegistersHostListeners() async throws {
        let view = try await player()
        defer { view.stopLoading() }
        let scene = EditorScene(layers: [.make(.nowPlaying), .make(.spectrum)])
        let json = String(decoding: try JSONEncoder().encode(scene), as: UTF8.self)
        let result = try await view.callAsyncJavaScript("""
        window.keiraEditor.update(JSON.parse(scene),{},null,0,false,true);
        return !window.sample && !window.track && !window.mediaStatus && !window.playback &&
            window.captions.includes('Northern Lights');
        """, arguments: ["scene": json], in: nil, contentWorld: .page)
        XCTAssertEqual(result as? Bool, true)
    }
}
