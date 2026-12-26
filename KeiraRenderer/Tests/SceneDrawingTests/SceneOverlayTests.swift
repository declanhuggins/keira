// SPDX-License-Identifier: MIT

@testable import SceneDrawing
import XCTest

final class SceneOverlayTests: XCTestCase {
    private let size = CGSize(width: 320, height: 180)
    private let cursor = CGPoint(x: 0.25, y: 0.5)
    private let hit = ScriptCursor(world: .zero, local: .zero, inside: true)

    private func load(_ controller: String, consumers: [Object], enabled: Bool = true,
                      disabled: Int = 0) throws -> (Bindings, [Object]) {
        var objects: [Object] = (0...128).map {
            ["id": $0, "image": "bar.png", "size": "10 10", "castshadow": false]
        }
        for (i, consumer) in consumers.enumerated() {
            objects[i].merge(consumer) { _, new in new }
        }
        // Verify the controller is run first even when painted last.
        objects[128]["visible"] = ["script": String(repeating: " ", count: 16_384) + controller, "value": true]
        let scene: Object = ["camera": ["eye": "0 0 1", "up": "0 1 0"], "objects": objects]
        let bindings = try Bindings([:], sceneScriptEnabled: enabled)
        var skipped = 0
        let fallback: (() -> Void)? = disabled == 0 ? nil : { skipped += 1 }
        let result = try document(JSONSerialization.data(withJSONObject: scene), limit: 1_048_576,
                                  sceneScriptEnabled: enabled, selecting: bindings, onDisabledScript: fallback)
        XCTAssertEqual(skipped, disabled)
        return (bindings, try XCTUnwrap(result["objects"] as? [Object]))
    }

    func testPanelClockAudioControlsAndRewind() throws {
        let (bindings, layers) = try load("""
        export var scriptProperties = createScriptProperties()
            .addSlider({name:'gain', value:2, min:1, max:3}).finish();
        var bins = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_16);
        var ticks = 0;
        export function init(value) { shared.bars = []; }
        export function update(value) {
            for (let i=0; i<16; i++) { shared.bars[i] = bins.average[i] * scriptProperties.gain; }
            ticks++;
            shared.minute = new Date().getUTCMinutes() + '/' + ticks;
            return value;
        }
        """, consumers: [
            ["alpha": ["script": "export function update(v){ return shared.bars[1]; }", "value": 1]],
            ["text": ["script": "export function update(v){ return shared.minute; }", "value": "paused"]],
            ["angles": ["script": "export function update(v){ v.z = 90; return v; }", "value": "0 0 0"]]
        ])
        XCTAssertTrue(bindings.usesSpectrum)
        XCTAssertFalse(bindings.usesMedia)
        let meter = try bindings.track(layers[0], "alpha", .white)
        let clock = try bindings.textTrack(layers[1]["text"])
        let angle = try bindings.track(layers[2], "angles", .zero, count: 3)
        var bins = [Float](repeating: 0, count: 128)
        bins[4] = 0.5
        bins[70] = 0.25
        for (t, label) in [(0, "12/1"), (60, "13/2"), (0, "12/1")] {
            try bindings.beginFrame(time: Double(t), canvas: size, size: size, pointer: nil, spectrum: bins,
                                    date: Date(timeIntervalSince1970: 720 + Double(t)))
            XCTAssertEqual(meter.at(0).x, 0.75)
            XCTAssertEqual(clock.value, label)
            XCTAssertEqual(angle.at(0).z, .pi / 2, accuracy: 0.00001)
        }
    }

    func testPressReleaseRequiresSameVisibleTargetAndConsumesOneCue() throws {
        let (bindings, layers) = try load("""
        export function init(v){ shared.active = false; }
        export function update(v){ return v; }
        """, consumers: [
            ["alpha": ["value": 0, "script": """
            export function cursorClick(event) {
                shared.active = !shared.active;
                if(shared.active) { thisScene.getLayer("beep").play(); }
                else { thisScene.getLayer("beep").stop(); }
            }
            export function update(v){ return shared.active ? 1 : 0; }
            """]]
        ])
        XCTAssertEqual(bindings.cursorLayers, [0])
        let alpha = try bindings.track(layers[0], "alpha", .white)
        let panel = try XCTUnwrap(bindings.overlay)
        for (i, inside) in [true, false, false, true, true, true, true, true].enumerated() {
            try bindings.advanceScripts(time: Double(i), canvas: size, size: size, pointer: cursor, spectrum: [],
                                        cursorHits: inside ? [0: hit] : [:], pointerDown: i % 2 == 0)
            XCTAssertEqual(alpha.at(0).x, (5...6).contains(i) ? 1 : 0)
            XCTAssertEqual(panel.consumeSounds(), i == 5 || i == 7 ? ["beep": i == 5] : [:])
            XCTAssertTrue(panel.consumeSounds().isEmpty)
        }
    }

    func testMediaIsExplicitAndChangeDriven() throws {
        let (bindings, layers) = try load(#"""
        var edits = 0;
        export function init(v){}
        export function mediaStatusChanged(event) { shared.enabled = event.enabled; }
        export function mediaPropertiesChanged(event) {
            edits++;
            shared.title = event.title.replace(/[\u{0080}-\u{FFFF}]/gu,"*") + edits;
        }
        export function mediaPlaybackChanged(event) { shared.play = event.state; }
        export function mediaTimelineChanged(event) { shared.seconds = event.position; }
        export function update(v){return v;}
        """#, consumers: [["text": ["value": "", "script": """
        export function update(v) {
            return shared.enabled ? shared.title + '/' + shared.play + '/' + shared.seconds : 'off';
        }
        """]]])
        let text = try bindings.textTrack(layers[0]["text"])
        for (i, value) in ["off", "caf*1/1/1", "caf*1/1/2", "off"].enumerated() {
            bindings.overlay?.media = try (1...2).contains(i) ?
                SceneMediaState(playback: .playing, title: "café", artist: "test", duration: 5, position: Double(i)) : nil
            try bindings.beginFrame(time: Double(i), canvas: size, size: size, pointer: nil)
            XCTAssertEqual(text.value, value)
        }
        XCTAssertThrowsError(try SceneMediaState(playback: .playing, title: "", artist: "", duration: .nan, position: 0))
    }

    func testMediaRemovalClearsRetainedPlaylistAndRestoresIdleTimeline() throws {
        let (bindings, layers) = try load("""
        export function init(v) { shared.list = ''; shared.duration = 1; }
        export function mediaPropertiesChanged(event) {
            if (event.title != '') { shared.list += event.title; }
        }
        export function mediaTimelineChanged(event) { shared.duration = event.duration; }
        export function update(v) { return v; }
        """, consumers: [["text": ["value": "", "script": """
        export function update(v) { return shared.list + '/' + shared.duration; }
        """]]])
        XCTAssertTrue(bindings.usesMedia)
        let text = try bindings.textTrack(layers[0]["text"])
        let song = try SceneMediaState(playback: .playing, title: "Test", artist: "", duration: 10, position: 2)
        let idle = try SceneMediaState(playback: .stopped, title: "", artist: "", duration: 0, position: 0)
        for (state, expected) in [(idle, "/1"), (song, "Test/10"), (idle, "/1"), (song, "Test/10"), (nil, "/1")] {
            bindings.overlay?.media = state
            try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(text.value, expected)
        }
    }

    func testFaultRollsBackStateAndOptOutKeepsSavedValues() throws {
        let source = """
        var n = 0;
        export function init(v) { shared.data = []; }
        export function update(v) { n++; shared.counter = n; return v; }
        """
        let consumers: [Object] = [
            ["text": ["script": "export function update(v){return '' + shared.counter;}", "value": "default"]],
            ["alpha": ["script": "export function update(v){ shared.data[engine.runtime] = 1; return v; }", "value": 1]]
        ]
        let (bindings, layers) = try load(source, consumers: consumers)
        let text = try bindings.textTrack(layers[0]["text"])
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(text.value, "1")
        XCTAssertThrowsError(try bindings.beginFrame(time: 128, canvas: size, size: size, pointer: nil))
        XCTAssertEqual(text.value, "1")
        try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(text.value, "2")
        let (off, saved) = try load(source, consumers: consumers, enabled: false, disabled: 3)
        XCTAssertNil(off.overlay)
        XCTAssertEqual(try off.textTrack(saved[0]["text"]).value, "default")
        let (unsupported, _) = try load(source + "function extra(){eval('');}", consumers: consumers, disabled: 3)
        XCTAssertFalse(unsupported.overlay?.active == true)
    }
}
