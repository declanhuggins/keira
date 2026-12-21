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
}
