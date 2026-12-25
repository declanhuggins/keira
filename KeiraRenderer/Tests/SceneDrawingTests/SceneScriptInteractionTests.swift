// SPDX-License-Identifier: MIT

import CoreGraphics
import XCTest
@testable import SceneDrawing

final class SceneScriptInteractionTests: XCTestCase {
    private let size = CGSize(width: 320, height: 180)

    func testBitwiseFlagsFollowExpressionPrecedenceAndSignedCoercion() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let track = try bindings.textTrack(["value": "saved", "script": """
            export function update() {
                const level = 0.879;
                const flags = 1 | 2 ^ 3 & 6;
                const active = 1 == 1 ^ false;
                const missing = shared.volume * 100 | 0;
                return (level * 100 | 0) + '% ' + flags + ' ' + (active == true) + ' ' + (active === true) + ' ' + missing;
            }
            """])
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(track.value, "87% 1 true false 0")
        XCTAssertEqual(try ScriptValue.number(4_294_967_295.9).operation("|", .number(0)), .number(-1))
        XCTAssertEqual(try ScriptValue.number(-4_294_967_297.1).operation("&", .number(7)), .number(7))
        XCTAssertEqual(try ScriptValue.number(.greatestFiniteMagnitude).operation("^", .boolean(true)), .number(1))
        XCTAssertEqual(try ScriptValue.text("01").operation("==", .text("1")), .boolean(false))
    }

    func testStorageIsScopedToSceneAndCommittedOnlyWithFrame() throws {
        func create() throws -> (Bindings, SceneTextTrack) {
            let bindings = try Bindings([:], sceneScriptEnabled: true)
            let track = try bindings.textTrack(["value": "saved", "script": """
                export function update() {
                    let key = "  origin  ".trim();
                    let before = localStorage.get(key);
                    shared.origin = "separate";
                    localStorage.set(key, new Vec3(engine.runtime, 2, 3));
                    if (engine.runtime == 2) return 1 / 0;
                    return shared.origin + (before ? before.x : "-") + localStorage.get(key).x;
                }
                """])
            return (bindings, track)
        }
        let (bindings, track) = try create()
        try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(track.value, "separate-1")
        XCTAssertThrowsError(try bindings.beginFrame(time: 2, canvas: size, size: size, pointer: nil))
        try bindings.beginFrame(time: 3, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(track.value, "separate13")
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(track.value, "separate-0")
        let (other, fresh) = try create()
        try other.beginFrame(time: 4, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(fresh.value, "separate-4")
    }

    func testStorageCannotRetainReferencesOrMultiplySharedBudget() throws {
        let shared = ScriptShared(nil)
        XCTAssertThrowsError(try shared.set("reference", .layer(0), inStorage: true))
        XCTAssertThrowsError(try shared.set(String(repeating: "k", count: 257), .boolean(true), inStorage: true))
        for n in 0..<128 { try shared.set(String(n), .number(Double(n)), inStorage: n % 2 == 0) }
        XCTAssertThrowsError(try shared.set("new", .number(1), inStorage: true))
        XCTAssertThrowsError(try shared.set("new", .number(1)))
        try shared.set("0", .boolean(false), inStorage: true)
        XCTAssertEqual(shared.stored("0"), .boolean(false))
        XCTAssertEqual(shared["0"], .undefined)
    }

    func testMediaSwitchResetTimelineAndHelperAtFrozenSceneTime() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let track = try bindings.textTrack(["value": "saved", "script": """
            export var scriptProperties = createScriptProperties()
                .addCheckbox({name: "invert", label: "Invert", value: false}).finish();
            let active, progress = 0, lastChange = 0, duration = 0;
            function reset() { progress = 0; }
            export function mediaPlaybackChanged(e) {
                active = e.state == MediaPlaybackEvent.PLAYBACK_PLAYING ^ scriptProperties.invert;
                switch (e.state) {
                    case MediaPlaybackEvent.PLAYBACK_STOPPED: reset(); break;
                    case MediaPlaybackEvent.PLAYBACK_PLAYING: lastChange = Date.now(); break;
                }
            }
            export function mediaPropertiesChanged(e) { if (e.duration != null) { duration = e.duration; reset(); } }
            export function mediaTimelineChanged(e) {
                if (e.duration && e.duration > 0) { progress = Math.min(1, (e.position || 0) / e.duration); }
            }
            export function update() { return active + " " + progress + " " + duration + " " + lastChange; }
            """])
        func check(_ state: SceneMediaState.Playback, _ position: Double, _ expected: String) throws {
            bindings.overlay?.media = try SceneMediaState(playback: state, title: "A", artist: "",
                                                          duration: 60, position: position)
            try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil,
                                    date: Date(timeIntervalSince1970: 123))
            XCTAssertEqual(track.value, expected)
        }
        try check(.playing, 30, "1 0.5 60 123000")
        try check(.paused, 15, "0 0.25 60 123000")
        try check(.stopped, 0, "0 0 60 123000")
        XCTAssertThrowsError(try SceneScriptProgram("export function mediaPlaybackChanged(e){ state = e.url; }"))
        XCTAssertThrowsError(try SceneScriptProgram("export function mediaPropertiesChanged(e){ shared.title = e.title; }"))
    }

    func testWorldTransformAndOpacityReadStagedParentWrites() throws {
        let script = """
            export function update(value) {
                let parent = thisLayer.getParent();
                parent.opacity = 0.5;
                parent.origin = new Vec3(100, 200, 7);
                const columns = thisLayer.getTransformMatrix().m;
                if (!value.hasOwnProperty('x') || value.hasOwnProperty('w') || parent.opacity.hasOwnProperty('x')) {
                    return value;
                }
                return new Vec3(columns[12], columns[13], columns[14] + parent.alpha);
            }
            """
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        try bindings.prepareLayerWrites(in: ["script": script])
        XCTAssertTrue(bindings.canWriteLayer("alpha"))
        let origin = try bindings.inLayer(0) { try bindings.layerTrack([:], "origin", .zero, count: 3) }
        let alpha = try bindings.inLayer(0) { try bindings.layerTrack([:], "alpha", .white) }
        let result = try bindings.inLayer(1) {
            try bindings.track(["scale": ["script": script, "value": "1 1 1"]], "scale", .white, count: 3)
        }
        bindings.setScriptLayers([
            ScriptLayer(name: "root", parent: nil, origin: origin, scale: Track(Vector(2, 3, 4, 0)),
                        angles: Track(Vector(0, 0, .pi / 2, 0)), size: size, visible: Track(.white),
                        alpha: alpha, color: Track(.white), angleScale: 180 / .pi),
            ScriptLayer(name: "child", parent: 0, origin: Track(Vector(4, 5, 6, 0)), scale: result,
                        angles: Track(.zero), size: size, visible: Track(.white), alpha: Track(.white), color: Track(.white))
        ])
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(result.at(0).x, 85, accuracy: 1e-9)
        XCTAssertEqual(result.at(0).y, 208, accuracy: 1e-9)
        XCTAssertEqual(result.at(0).z, 31.5, accuracy: 1e-9)
        XCTAssertEqual(alpha.at(0).x, 0.5)
    }

    func testLiteralLayerAliasEnablesOnlyTheNamedCaptionAndKeepsEffectRegistration() throws {
        let source = """
            let caption;
            export function init() {
                caption = thisScene.getLayer("percentage");
                caption.visible = true;
                caption.text = "42%";
                caption.getEffect("Fade").visible = true;
            }
            """
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let objects: [Object] = [
            ["name": "controller", "alpha": ["script": source]],
            ["name": "hidden notes"], ["name": "percentage"], ["name": "percentage"]
        ]
        try bindings.prepareLayerWrites(in: ["objects": objects])
        for i in objects.indices {
            try bindings.inLayer(i) {
                XCTAssertEqual(bindings.canWriteLayer("visible"), i == 2)
                XCTAssertEqual(bindings.canWriteLayer("text"), i == 2)
                let effect = try bindings.effectVisibility(["name": "Fade", "visible": false])
                XCTAssertNotNil(effect.layerChannel)
            }
        }
    }

    func testAmbiguousLayerAliasesKeepAllCandidatesWritable() throws {
        for extra in ["caption = thisScene.getLayer('other');", "let caption = thisLayer;",
                      "if (value) { const caption = thisLayer; caption.visible = false; }",
                      "function helper(caption) { caption.visible = false; }"] {
            let script = """
                let caption;
                export function init() { caption = thisScene.getLayer('label'); }
                export function update(value) { caption.visible = true; }
                \(extra.hasPrefix("function") ? extra : "function helper(value) { \(extra) }")
                """
            let bindings = try Bindings([:], sceneScriptEnabled: true)
            let objects: [Object] = [["name": "label", "alpha": ["script": script]], ["name": "other"]]
            try bindings.prepareLayerWrites(in: ["objects": objects])
            XCTAssertTrue(bindings.inLayer(1) { bindings.canWriteLayer("visible") }, extra)
        }
    }
}
