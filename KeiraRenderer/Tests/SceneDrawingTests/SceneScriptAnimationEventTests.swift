// SPDX-License-Identifier: MIT

import XCTest
@testable import SceneDrawing

final class SceneScriptAnimationEventTests: XCTestCase {
    func testMirroredMarkersDoNotRepeatTheirEndpoints() throws {
        XCTAssertNil(ScriptAnimationMarker(frame: 2, label: "invalid", duration: 2))
        let markers = try (0...2).map { index in
            try XCTUnwrap(ScriptAnimationMarker(frame: Double(index), label: #"{"name":"tick"}"#, duration: 2))
        }
        let clip = PuppetClip(mode: .mirror, fps: 1, duration: 2, samples: [], alpha: [], tracks: [], markers: markers)
        let scripts = SceneScripts(properties: [:], previous: nil)
        let source = """
            export function animationEvent(event, value) {
                return 10 * value + event.frame;
            }
            """
        scripts.currentLayer = 0
        let slot = try scripts.bind(source, field: "alpha", base: .zero, width: 1, overrides: [:])
        let one = Track(.white)
        try scripts.animations.register(clip, layer: 0, rate: one, visible: one, blend: one)
        let size = CGSize(width: 1, height: 1)
        try scripts.advance(time: 4, canvas: size, size: size, pointer: nil, spectrum: [], clock: SceneWallClock())
        XCTAssertEqual(slot.value.x, 1210)
    }

    func testPuppetMarkersOwnNamedTimelineAndSoundAcrossSkipsAndRewind() throws {
        let source = """
            let lamp, sound;
            export function init(value) {
                lamp = thisScene.getLayer("Lamp");
                sound = thisScene.getLayer("Sound");
                sound.stop();
                return value;
            }
            export function animationEvent(event, value) {
                if (event.name == "on") {
                    lamp.getAnimation("flash").play();
                    sound.play();
                    return value + 1;
                }
                if (event.name == "off") {
                    lamp.getAnimation("flash").stop();
                    sound.stop();
                }
            }
            """
        let owner: Object = ["alpha": ["script": source, "value": 0]]
        let timeline: Object = ["name": "flash", "fps": 1, "frames": 1, "mode": "mirror",
            "startpaused": true, "keyframes": [["frame": 0, "value": 0, "interpolation": "linear"],
                                               ["frame": 1, "value": 1]]]
        let lamp: Object = ["alpha": ["animation": timeline, "value": 0]]
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        try bindings.prepareLayerWrites(in: ["objects": [owner, lamp]])
        let markers = try ["on", "off"].enumerated().map { i, name in
            try XCTUnwrap(ScriptAnimationMarker(frame: Double(i), label: "{\"name\":\"\(name)\"}", duration: 2))
        }
        let clip = PuppetClip(mode: .loop, fps: 1, duration: 2, samples: [], alpha: [], tracks: [], markers: markers)
        let white = Track(.white)
        let control = try bindings.inLayer(0) {
            try bindings.registerMarkers(clip, rate: white, visible: white, blend: white)
            return try bindings.layerTrack(owner, "alpha", .zero)
        }
        let flash = try bindings.inLayer(1) { try bindings.layerTrack(lamp, "alpha", .zero) }
        func layer(_ name: String, _ alpha: Track) -> ScriptLayer {
            ScriptLayer(name: name, parent: nil, origin: nil, scale: white, angles: Track(.zero), size: .zero,
                        visible: white, alpha: alpha, color: white)
        }
        var audio = layer("Sound", white)
        audio.soundVolume = white
        bindings.setScriptLayers([layer("Control", control), layer("Lamp", flash), audio])
        func tick(_ time: Double) throws -> Double {
            try bindings.beginFrame(time: time, canvas: CGSize(width: 4, height: 4),
                                    size: CGSize(width: 4, height: 4), pointer: nil)
            return flash.at(time).x
        }
        XCTAssertEqual(try tick(0.5), 0.5)
        XCTAssertEqual(bindings.scriptSounds()[2], .play)
        XCTAssertEqual(try tick(0.5), 0.5)
        XCTAssertTrue(bindings.scriptSounds().isEmpty)
        XCTAssertEqual(try tick(1.2), 0)
        XCTAssertEqual(bindings.scriptSounds()[2], .stop)
        XCTAssertEqual(try tick(4.25), 0.25)
        XCTAssertEqual(control.at(4.25).x, 3)
        XCTAssertEqual(try tick(0.25), 0.25)
        XCTAssertEqual(control.at(0.25).x, 1)
        XCTAssertThrowsError(try tick(150))
        XCTAssertEqual(control.at(150).x, 1)
        XCTAssertEqual(try tick(0.5), 0.5)
    }
}
