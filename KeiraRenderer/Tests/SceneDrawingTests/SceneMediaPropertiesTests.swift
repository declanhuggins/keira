// SPDX-License-Identifier: MIT

import XCTest
@testable import SceneDrawing

final class SceneMediaPropertiesTests: XCTestCase {
    private let size = CGSize(width: 32, height: 18)

    private func label(_ source: String, enabled: Bool = true, skipped: Int = 0) throws -> (Bindings, SceneTextTrack) {
        let layer: Object = ["text": ["script": source, "value": "Editor label"]]
        let bytes = try JSONSerialization.data(withJSONObject: ["objects": [layer]])
        let bindings = try Bindings([:], sceneScriptEnabled: enabled)
        var count = 0
        let scene = try document(bytes, limit: 1_048_576, sceneScriptEnabled: enabled,
                                 selecting: bindings, onDisabledScript: { count += 1 })
        XCTAssertEqual(count, skipped)
        let layers = try XCTUnwrap(scene["objects"] as? [Object])
        let track = try bindings.textTrack(layers[0]["text"])
        try bindings.validateScripts(in: scene)
        return (bindings, track)
    }

    func testIdleUsesScriptInitializersAndMetadataChangesAtPausedTime() throws {
        let source = """
        let album = '', artist = '', name = '';
        export function mediaPropertiesChanged(e) {
            album = e.albumTitle;
            artist = e.albumArtist;
            name = e.title;
        }
        export function update(value) { return album + artist + name; }
        """
        let (bindings, track) = try label(source)
        XCTAssertTrue(bindings.usesMedia)
        func check(_ media: SceneMediaState?, _ expected: String, at time: Double = 2) throws {
            bindings.overlay?.media = media
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(track.value, expected)
        }
        try check(nil, "")
        let first = try SceneMediaState(playback: .playing, title: "C", artist: "Other", albumTitle: "A",
                                        albumArtist: "B", duration: 60, position: 3)
        try check(first, "ABC")
        try check(SceneMediaState(playback: .playing, title: "C", artist: "Other", albumTitle: "D",
                                  albumArtist: "B", duration: 60, position: 3), "DBC")
        try check(nil, "")
        try check(first, "ABC", at: 1)
        let (disabled, saved) = try label(source, enabled: false, skipped: 1)
        XCTAssertFalse(disabled.usesMedia)
        try disabled.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(saved.value, "Editor label")
    }

    func testDirectMediaWritesAndUnsupportedMetadataFallback() throws {
        let (bindings, track) = try label("export function mediaPropertiesChanged(info) { thisLayer.text = info.artist; }")
        bindings.overlay?.media = try SceneMediaState(playback: .paused, title: "Name", artist: "🎸", duration: 1, position: 1)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(track.value, "🎸")
        bindings.overlay?.media = nil
        try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(track.value, "")
        let (_, saved) = try label("export function mediaPropertiesChanged(info) { thisLayer.text = info.unknown; }",
                                   skipped: 1)
        XCTAssertEqual(saved.value, "Editor label")
        XCTAssertThrowsError(try SceneMediaState(playback: .paused, title: "", artist: "",
                                                 albumTitle: String(repeating: "x", count: 1025), duration: 1, position: 1))
    }

    func testDirectTransportAndStatusEventsDriveLabelsAtFrozenSceneTime() throws {
        let (bindings, track) = try label("""
        let label = '', seconds = 0, playback = 0, active = false;
        export function mediaStatusChanged(e) { active = e.enabled; }
        export function mediaPlaybackChanged(e) { playback = e.state; }
        export function mediaTimelineChanged(e) { seconds = e.position / e.duration; }
        export function mediaPropertiesChanged(e) { label = e.title; }
        export function update(v) {
            if (!active) return 'off';
            if (playback == MediaPlaybackEvent.PLAYBACK_STOPPED) return 'idle';
            return label + (playback == MediaPlaybackEvent.PLAYBACK_PAUSED ? ' paused ' : ' playing ') + seconds;
        }
        """)
        func check(_ media: SceneMediaState?, _ value: String) throws {
            bindings.overlay?.media = media
            try bindings.beginFrame(time: 2, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(track.value, value)
        }
        try check(nil, "off")
        try check(SceneMediaState(playback: .stopped, title: "", artist: "", duration: 0, position: 0), "idle")
        try check(SceneMediaState(playback: .playing, title: "A", artist: "", duration: 60, position: 30), "A playing 0.5")
        try check(SceneMediaState(playback: .paused, title: "A", artist: "", duration: 60, position: 30), "A paused 0.5")
        try check(SceneMediaState(playback: .paused, title: "A", artist: "", duration: 60, position: 15), "A paused 0.25")
        try check(SceneMediaState(playback: .playing, title: "B", artist: "", duration: 0, position: 0), "B playing 0")
        try check(nil, "off")
    }

    func testPlaybackVisibilityAndCrossPropertyFallback() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let source = """
        export function mediaPlaybackChanged(e) {
            if (e.state == MediaPlaybackEvent.PLAYBACK_PLAYING || e.state == MediaPlaybackEvent.PLAYBACK_PAUSED) {
                thisLayer.visible = true;
            } else if (e.state === MediaPlaybackEvent.PLAYBACK_STOPPED) {
                thisLayer.visible = false;
            }
        }
        """
        let visibility = try bindings.track(["visible": ["value": true, "script": source]], "visible", .white)
        XCTAssertTrue(bindings.usesMedia)
        try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(visibility.at(1).x, 0)
        for state: SceneMediaState.Playback in [.playing, .paused, .stopped] {
            bindings.overlay?.media = try SceneMediaState(playback: state, title: "", artist: "", duration: 0, position: 0)
            try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(visibility.at(1).x, state == .stopped ? 0 : 1)
        }
        XCTAssertThrowsError(try SceneScriptProgram("export function init(v){thisLayer.alpha = 1;}" + source))
        XCTAssertThrowsError(try SceneScriptProgram("export function mediaTimelineChanged(e){value = e.title;}"))
    }

    func testPausedTimelineRestartsOnTrackChangeButKeepsPlayingAcrossPositionUpdates() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let fade = """
        export function mediaThumbnailChanged(e) {
            if (thisLayer.visible) {
                thisLayer.alpha = 0;
                thisObject.getAnimation().play();
            }
        }
        """
        let control = """
        export function init(value) { if (thisLayer.visible) { thisLayer.alpha = 1; } }
        export function mediaPlaybackChanged(info) { thisLayer.visible = info.state != 0; }
        """
        let timeline: Object = ["mode": "single", "fps": 10, "startpaused": true,
                                "keyframes": [["frame": 0, "value": 0, "interpolation": "linear"],
                                              ["frame": 10, "value": 1]]]
        let object: Object = ["visible": ["value": true, "script": control],
                              "alpha": ["value": 1, "animation": timeline, "script": fade]]
        let scale = try bindings.inLayer(0) { try bindings.track(["scale": object["alpha"]!], "scale", .white) }
        let visible = try bindings.inLayer(0) { try bindings.track(object, "visible", .white) }
        let alpha = try bindings.inLayer(0) { try bindings.track(object, "alpha", .zero) }
        let one = Track(.white)
        bindings.setScriptLayers([ScriptLayer(name: "Label", parent: nil, origin: nil, scale: scale, angles: one,
                                              size: size, visible: visible, alpha: alpha, color: one)])
        func sample(_ time: Double, _ track: String?, _ seconds: Double = 0) throws -> Double {
            bindings.overlay?.media = try track.map {
                try SceneMediaState(playback: .playing, title: $0, artist: "Artist", duration: 9, position: seconds)
            }
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(visible.at(time).x, track == nil ? 0 : 1)
            return alpha.at(time).x
        }
        _ = try sample(0, nil)
        XCTAssertEqual(try sample(5, "A"), 0)
        XCTAssertEqual(try sample(5.5, "A", 1), 0.5, accuracy: 0.001)
        XCTAssertEqual(scale.at(5.5).x, 0.5, accuracy: 0.001)
        XCTAssertEqual(try sample(6, "A", 1), 1)
        XCTAssertEqual(try sample(6, "B"), 0)
        XCTAssertEqual(try sample(6.25, "B"), 0.25, accuracy: 0.001)
        _ = try sample(7, nil)
        XCTAssertEqual(try sample(1, "A"), 0)
    }

    func testThumbnailColorsAreBoundedAndResetWithoutArtwork() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let source = """
        let theme = new Vec3(0);
        export function mediaThumbnailChanged(meta) {
            theme = meta.primaryColor;
            shared.ink = meta.textColor;
        }
        export function update() { return theme; }
        """
        let tint = try bindings.track(["color": ["value": "0 0 0", "script": source]], "color", .zero, count: 3)
        let colors: [UInt32] = [0xff8000, 0, 0, 0xffffff, 0xffffff]
        func playing(_ palette: [UInt32]?) throws -> SceneMediaState {
            try SceneMediaState(playback: .playing, title: "Title", artist: "", duration: 1, position: 0, colors: palette)
        }
        XCTAssertThrowsError(try playing([]))
        XCTAssertThrowsError(try playing([0x1000000, 0, 0, 0, 0]))
        XCTAssertThrowsError(try SceneScriptProgram("export function mediaThumbnailChanged(e) { x = e.url; }"))
        for palette in [nil, colors, nil] {
            bindings.overlay?.media = try playing(palette)
            try bindings.beginFrame(time: 2, canvas: size, size: size, pointer: nil)
            let expected = palette == nil ? Vector.zero : Vector(1, 128.0 / 255, 0, 0)
            XCTAssertEqual(tint.at(2), expected)
        }
    }

    func testPlaybackRespectsUserVisibilityAndRechecksUnchangedPlayerOnLiveToggle() throws {
        let layer: Object = ["visible": ["user": "showPanel", "value": false, "script": """
            export function mediaPlaybackChanged(event) {
                thisLayer.visible = event.state != MediaPlaybackEvent.PLAYBACK_STOPPED;
            }
            """]]
        let track = try SceneMediaState(playback: .playing, title: "Demo", artist: "", duration: 20, position: 0)
        var previous: Bindings?
        for (enabled, playing) in [(false, true), (true, true), (false, true), (true, false)] {
            let bindings = try Bindings(["showPanel": String(enabled)], sceneScriptEnabled: true, previous: previous)
            let visible = try bindings.track(layer, "visible", .white)
            bindings.overlay?.media = playing ? track : nil
            try bindings.beginFrame(time: 4, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(visible.at(4).x, enabled && playing ? 1 : 0)
            previous = bindings
        }
    }

    func testHiddenEffectReceivesMediaPaletteWithSavedValuesEnabled() throws {
        let source = """
        let tint;
        export function mediaThumbnailChanged(e) { tint = e.primaryColor; }
        export function update(value) { return tint; }
        """
        let pass: Object = ["constantshadervalues": ["color": ["value": "0 1 0", "script": source]]]
        let effect: Object = ["visible": false, "passes": [pass]]
        let bytes = try JSONSerialization.data(withJSONObject: ["objects": [["effects": [effect]]]])
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let scene = try document(bytes, limit: 4096, sceneScriptEnabled: true, selecting: bindings,
                                 onDisabledScript: { XCTFail("A hidden effect can still receive media events") })
        let layer = try XCTUnwrap((scene["objects"] as? [Object])?.first)
        let hidden = try XCTUnwrap((layer["effects"] as? [Object])?.first)
        let input = try XCTUnwrap((hidden["passes"] as? [Object])?.first)
        let values = try XCTUnwrap(input["constantshadervalues"] as? Object)
        let track = try bindings.track(values, "color", .zero, count: 3)
        try bindings.validateScripts(in: scene)
        XCTAssertTrue(bindings.usesMedia)
        for primary: UInt32 in [0xff0000, 0x0000ff] {
            bindings.overlay?.media = try SceneMediaState(playback: .playing, title: "A", artist: "",
                                                         duration: 10, position: 0, colors: [primary, 0, 0, 0, 0])
            try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(track.at(0), primary == 0xff0000 ? Vector(1, 0, 0, 0) : Vector(0, 0, 1, 0))
        }
    }

    func testDisabledPassStillValidatesAndCountsUnsupportedMediaBinding() throws {
        let source = "export function mediaThumbnailChanged(e) { tint = e.url; }"
        let pass: Object = ["constantshadervalues": ["color": ["value": "0 1 0", "script": source]]]
        let effect: Object = ["visible": false, "passes": [pass]]
        let bytes = try JSONSerialization.data(withJSONObject: ["objects": [["effects": [effect]]]])
        var skipped = 0
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let scene = try document(bytes, limit: 4096, sceneScriptEnabled: true, onDisabledScript: { skipped += 1 })
        try bindings.validateScripts(in: scene)
        XCTAssertEqual(skipped, 1)
    }
}
