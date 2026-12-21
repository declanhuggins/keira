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
}
