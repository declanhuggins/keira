// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneScriptTests: XCTestCase {
    private let size = CGSize(width: 80, height: 60)

    private func track(_ source: String, _ bindings: Bindings, key: String = "origin",
                       base: Any = "1 2 3", width: Int = 3) throws -> Track {
        try bindings.track([key: ["value": base, "script": source]], key, .zero, count: width)
    }

    func testExplicitOptInAndVisibleRenderedMotion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let dot = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try context.writePNGRepresentation(of: dot, to: dir.appendingPathComponent("dot.png"),
                                          format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let script = """
            'use strict';
            /* first sample uses the authored position */
            let anchor;
            export function init(v) { anchor = v.copy(); }
            export function update(v) {
                v.x = anchor.x + engine.userProperties.travel * Math.sin(engine.runtime * Math.PI / 2);
                return v;
            }
            """
        let scene: Object = [
            "general": ["orthogonalprojection": ["width": 80, "height": 60]],
            "objects": [["image": "dot.png", "size": "10 10",
                         "origin": ["value": "20 30 0", "script": script],
                         "color": ["value": "1 1 1", "script": "export function update() { return new Vec3(1,0,0); }"]]]
        ]
        let url = dir.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: url)
        let archive = try SceneArchive(manifestURL: url)
        XCTAssertThrowsError(try SceneComposition(archive: archive))
        let composition = try SceneComposition(archive: archive, properties: ["travel": "25"], sceneScriptEnabled: true)
        XCTAssertFalse(composition.isStatic)
        XCTAssertFalse(composition.usesSpectrum)
        func color(_ t: Double, at x: Int) throws -> [UInt8] {
            let image = try composition.frame(at: t, size: size, pointer: nil)
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: 30, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes
        }
        XCTAssertEqual(try color(0, at: 20), [255, 0, 0, 255])
        XCTAssertEqual(try color(1, at: 45), [255, 0, 0, 255])
        XCTAssertEqual(try color(1, at: 20), [0, 0, 0, 255])
        try composition.update(properties: ["travel": "35"])
        XCTAssertEqual(try color(1, at: 55), [255, 0, 0, 255])
    }

    func testPersistentGlobalsChangedKeysFrameTimeRewindAndResize() throws {
        let program = """
            let speed = 0;
            let edits = 0;
            let height = 0;
            export function init(p) { height = engine.screenResolution.y; p.x += 1; return p; }
            export function applyUserProperties(p) {
                if (p.hasOwnProperty("speed")) { speed = p.speed; edits++; }
            }
            export function resizeScreen(dims) { height = dims.y; }
            export function update(p) {
                p.x += engine.frametime * speed;
                p.y = height;
                p.z = edits;
                return p;
            }
            """
        let initial = try Bindings(["speed": "4"], sceneScriptEnabled: true)
        let a = try track(program, initial)
        try initial.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(a.at(0), Vector(2, 60, 1, 0))
        try initial.beginFrame(time: 0.5, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(a.at(0.5), Vector(4, 60, 1, 0))
        let changed = try Bindings(["speed": "6"], sceneScriptEnabled: true, previous: initial)
        let b = try track(program, changed)
        try changed.beginFrame(time: 1, canvas: size, size: CGSize(width: 80, height: 70), pointer: nil)
        XCTAssertEqual(b.at(1), Vector(7, 70, 2, 0))
        XCTAssertEqual(a.at(1), Vector(4, 60, 1, 0))
        let other = try Bindings(["speed": "6", "else": "true"], sceneScriptEnabled: true, previous: changed)
        let c = try track(program, other)
        try other.beginFrame(time: 2, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(c.at(2), Vector(13, 60, 2, 0))
        try other.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(c.at(0), Vector(2, 60, 1, 0))
    }

    func testScriptControlsAreTypedAndLiveOverridesPrecedeUpdate() throws {
        let source = """
            export var scriptProperties = createScriptProperties()
                .addSlider({name: 'speed', label: 'Speed', value: 4, min: -10, max: 10, integer: true})
                .addCheckbox({name: 'enabled', label: 'Enable', value: true})
                .addColor({name: 'tint', label: 'Color', value: new Vec3(0.5, 0.25, 0.75)})
                .addCombo({name: 'mode', label: 'Mode', options: [{label: 'Blue', value: 'b'}]})
                .finish();
            export function update(v) {
                if (scriptProperties.enabled && scriptProperties.mode === 'b') {
                    v.z += scriptProperties.speed * scriptProperties.tint.z;
                }
                return v;
            }
            """
        let obj: Object = ["angles": ["value": "0 0 0", "script": source,
                                      "scriptproperties": ["speed": ["user": "rate"]]]]
        let initial = try Bindings([:], sceneScriptEnabled: true)
        let a = try initial.track(obj, "angles", .zero, count: 3)
        try initial.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(a.at(0).z, 3)
        let updated = try Bindings(["rate": "8"], sceneScriptEnabled: true, previous: initial)
        let b = try updated.track(obj, "angles", .zero, count: 3)
        try updated.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(b.at(1).z, 9)
        let malformed = try Bindings(["rate": "nan"], sceneScriptEnabled: true, previous: updated)
        XCTAssertThrowsError(try malformed.track(obj, "angles", .zero, count: 3))
        XCTAssertThrowsError(try SceneScriptProgram(source.replacingOccurrences(of: "value: 4", with: "value: Date.now()")))
    }

    func testLocalClockDrivesTimelinesAndScriptsIndependentlyOfPlaybackSpeed() throws {
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: -5 * 3600))
        let bindings = try Bindings([:], sceneScriptEnabled: true, clock: SceneWallClock(zone: zone))
        let timeline: Object = ["mode": "time_of_day", "frames": 24, "fps": 30,
                                "keyframes": [["frame": 0, "value": 0, "interpolation": "linear"],
                                              ["frame": 24, "value": 1]]]
        let opacity = try bindings.track(["alpha": ["animation": timeline]], "alpha", .zero)
        let script = try track("export function update() { return engine.timeOfDay; }",
                               bindings, key: "brightness", base: "1", width: 1)
        XCTAssertFalse(opacity.isConstant)
        for (elapsed, hour) in [(0.0, 5.0), (0.25, 17.0), (20.0, 23.0), (21.0, 29.0)] {
            let date = Date(timeIntervalSince1970: hour * 3600)
            try bindings.beginFrame(time: elapsed, canvas: size, size: size, pointer: nil, date: date)
            let expected = (hour - 5).truncatingRemainder(dividingBy: 24) / 24
            XCTAssertEqual(opacity.at(elapsed).x, expected, accuracy: 1e-9)
            XCTAssertEqual(script.at(elapsed).x, expected, accuracy: 1e-9)
        }
    }

    func testCursorCropCoordinatesAndUserColors() throws {
        let bindings = try Bindings(["tint": "0.25 0.5 1", "shown": "true"], sceneScriptEnabled: true)
        let origin = try track("""
            export function update() {
                const cursor = input.cursorWorldPosition;
                return new Vec3(cursor.x, cursor.y, input.cursorScreenPosition.y);
            }
            """, bindings)
        let tint = try track("""
            export function update(v) {
                return engine.userProperties.shown ? engine.userProperties['tint'].multiply(2).clamp(0,1) : v;
            }
            """, bindings, key: "color")
        let scale = try track("export function init() { return 2; }", bindings, key: "scale")
        try bindings.beginFrame(time: 0, canvas: size, size: CGSize(width: 120, height: 120),
                                pointer: CGPoint(x: 0.25, y: 0.75))
        XCTAssertEqual(origin.at(0), Vector(25, 15, 90, 0))
        XCTAssertEqual(tint.at(0), Vector(0.5, 1, 1, 0))
        XCTAssertEqual(scale.at(0), Vector(2, 2, 2, 0))
    }

    func testBoundAnimationsRespectDelayEasingAndLiveReplacement() throws {
        let bindings = try Bindings(["end": "8"], sceneScriptEnabled: true)
        let source = """
            export function applyUserProperties(changed) {
                if (changed.hasOwnProperty('end')) {
                    engine.animate(thisLayer, 'origin', new Vec3(changed.end), {
                        milliseconds: 2000, delayseconds: 1, easing: IEngineAnimationOptions.EASING_EASE_IN
                    });
                }
            }
            """
        let movement = try track(source, bindings, base: "0 0 0")
        let opacity = try track("""
            export function init() {
                engine.animate(thisLayer, "alpha", 1, 0, {seconds: 4});
            }
            """, bindings, key: "alpha", base: "0", width: 1)
        for time in [0.0, 1.0, 2.0] {
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(movement.at(time).x, time == 2 ? 2 : 0)
            XCTAssertEqual(opacity.at(time).x, 1 - time / 4)
        }
        let replacement = try Bindings(["end": "6"], sceneScriptEnabled: true, previous: bindings)
        let next = try track(source, replacement, base: "0 0 0")
        try replacement.beginFrame(time: 2, canvas: size, size: size, pointer: nil)
        try replacement.beginFrame(time: 4, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(next.at(4), Vector(3, 3, 3, 0))
        try replacement.beginFrame(time: 6, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(next.at(6), Vector(6, 6, 6, 0))
        XCTAssertThrowsError(try SceneScriptProgram(source.replacingOccurrences(
            of: "delayseconds: 1", with: "onComplete: () => {}"
        )))
    }

    func testHostSpectrumOnlySilentByDefaultAndBoundedStereoDownsampling() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let source = """
            const bass = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_16);
            const mid = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_32);
            const all = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_64);
            export function update() {
                return new Vec3(bass.left[0], mid.right[0], all.average[all.average.length - 1]);
            }
            """
        XCTAssertFalse(bindings.usesSpectrum)
        let t = try track(source, bindings)
        XCTAssertTrue(bindings.usesSpectrum)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(t.at(0), .zero)
        var bins = [Float](repeating: 0, count: 128)
        bins[0] = 1
        bins[64] = 0.5
        bins[63] = 0.25
        bins[127] = 0.75
        try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil, spectrum: bins)
        XCTAssertEqual(t.at(1), Vector(1, 0.5, 0.5, 0))
        bins[0] = .nan
        XCTAssertThrowsError(try bindings.beginFrame(time: 2, canvas: size, size: size, pointer: nil, spectrum: bins))
        XCTAssertThrowsError(try bindings.beginFrame(time: 2, canvas: size, size: size, pointer: nil, spectrum: [1]))
        XCTAssertEqual(t.at(2), Vector(1, 0.5, 0.5, 0))
    }

    func testOverlayAudioRetainsStereoPeaksWithinEachGroup() {
        var bins = [Float](repeating: 0, count: 128)
        bins[3] = 1
        bins[4] = 0.25
        bins[64] = 0.5
        let frame = OverlayFrame(time: 0, delta: 0, date: .distantPast, size: size,
                                 cursor: nil, down: false, spectrum: bins, shared: [:], seed: 0)
        XCTAssertEqual(frame.audio("average", 16, 0).scalar, 0.75)
        XCTAssertEqual(frame.audio("left", 16, 1).scalar, 0.25)
        XCTAssertEqual(frame.audio("left", 32, 0).scalar, 0)
        XCTAssertEqual(frame.audio("left", 32, 1).scalar, 1)
        XCTAssertEqual(frame.audio("right", 32, 0).scalar, 0.5)
        XCTAssertEqual(frame.audio("average", 64, 3).scalar, 0.5)
        XCTAssertEqual(frame.audio("left", 16, 16).scalar, 0)
    }

    func testNoUnboundedSyntaxDynamicCallsOrUntrackedScripts() throws {
        for source in [
            "export function update(v) { while (true) {} }",
            "export function update() { return eval('1'); }",
            "export function update(v) { return v.constructor('1'); }",
            "export function update(v) { return v['constructor']('1'); }",
            "export function update(v) { return engine.openUserShortcut('x'); }",
            "export function update(v) { return fetch('x'); }",
            "export function update() { return new Function('x'); }",
            "export function update(v) { return update(v); }",
            "export function update() { /* unfinished",
            "export function update(v) { return " + String(repeating: "!", count: 200) + "v; }",
            "export function update(v) { return v" + String(repeating: ".x", count: 200) + "; }",
            String(repeating: " ", count: 16_385)
        ] { XCTAssertThrowsError(try SceneScriptProgram(source)) }
        let valid = "export function update() { return 1; }"
        XCTAssertThrowsError(try track(valid, Bindings([:])))
        let enabled = try Bindings([:], sceneScriptEnabled: true)
        XCTAssertThrowsError(try enabled.validateScripts(in: ["untouched": ["script": valid]]))
        let data = try JSONSerialization.data(withJSONObject: ["items": Array(repeating: ["script": valid], count: 65)])
        XCTAssertThrowsError(try document(data, limit: 16_384, sceneScriptEnabled: true))
    }

    func testFailedFrameDoesNotCommitPartialStateAndBudgetsAreEnforced() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let a = try track("export function update(v) { v.x++; return v; }", bindings)
        _ = try track("export function update() { return 1 / (engine.runtime - 1); }", bindings)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(a.at(0).x, 2)
        XCTAssertThrowsError(try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil))
        XCTAssertEqual(a.at(1).x, 2)
        try bindings.beginFrame(time: 2, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(a.at(2).x, 3)
        let budget = ScriptBudget(instructions: 1)
        try budget.step()
        XCTAssertThrowsError(try budget.step())
        XCTAssertThrowsError(try ScriptBudget(duration: .seconds(-1)).step())
    }

    func testOneMissedDeadlineHoldsCompletedValuesWithoutExtendingBudget() throws {
        let scripts = SceneScripts(properties: [:], previous: nil)
        let clock = SceneWallClock()
        let slot = try scripts.bind("export function update(v) { return v + 1; }", field: "alpha",
                                    base: .zero, width: 1, overrides: [:])
        func tick(_ time: Double, _ budget: ScriptBudget) throws {
            try scripts.advance(time: time, canvas: size, size: size, pointer: nil,
                                spectrum: [], clock: clock, budget: budget)
        }
        func expired() -> ScriptBudget { ScriptBudget(duration: .seconds(-1)) }
        XCTAssertThrowsError(try tick(0, expired()))
        try tick(0, ScriptBudget())
        XCTAssertEqual(slot.value.x, 1)
        XCTAssertEqual(scripts.heldFrames, 0)
        try tick(1, expired())
        XCTAssertEqual(scripts.heldFrames, 1)
        XCTAssertEqual(slot.value.x, 1)
        try tick(2, ScriptBudget())
        XCTAssertEqual(slot.value.x, 2)
        XCTAssertThrowsError(try tick(3, ScriptBudget(instructions: 1)))
        XCTAssertThrowsError(try tick(0, expired()))
        try tick(4, expired())
        XCTAssertThrowsError(try tick(5, expired()))
        XCTAssertEqual(scripts.heldFrames, 2)
        XCTAssertEqual(slot.value.x, 2)
    }

    func testSavedPlaybackMayDeferOneInitialDeadlineWithoutLosingProperties() throws {
        let scripts = SceneScripts(properties: ["amount": "4"], previous: nil, allowInitialHold: true)
        let source = """
            export function applyUserProperties(p) { shared.amount = p.amount; }
            export function update(v) { return v + shared.amount; }
            """
        let slot = try scripts.bind(source, field: "alpha", base: .init(repeating: 2), width: 1, overrides: [:])
        let clock = SceneWallClock()
        func tick(_ engine: SceneScripts, _ budget: ScriptBudget) throws {
            try engine.advance(time: 0, canvas: size, size: size, pointer: nil,
                               spectrum: [], clock: clock, budget: budget)
        }
        func expired() -> ScriptBudget { ScriptBudget(duration: .seconds(-1)) }
        XCTAssertThrowsError(try tick(scripts, ScriptBudget(instructions: 1)))
        XCTAssertEqual(scripts.heldFrames, 0)
        try tick(scripts, expired())
        XCTAssertEqual(scripts.heldFrames, 1)
        XCTAssertEqual(slot.value.x, 2)
        XCTAssertFalse(slot.state.initialized)
        XCTAssertThrowsError(try tick(scripts, expired()))
        try tick(scripts, ScriptBudget())
        XCTAssertEqual(slot.value.x, 6)
        let replacement = SceneScripts(properties: ["amount": "5"], previous: scripts, allowInitialHold: true)
        _ = try replacement.bind(source, field: "alpha", base: .init(repeating: 2), width: 1, overrides: [:])
        XCTAssertThrowsError(try tick(replacement, expired()))
    }

    func testManySmallProgramsShareOneFrameBudget() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let source = "export function update(v) {" + String(repeating: "v.x++;", count: 96) + "return v;}"
        let tracks = try (0..<48).map { _ in try track(source, bindings) }
        XCTAssertThrowsError(try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)) { error in
            guard case SceneDrawingError.budget("SceneScript execution") = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
        XCTAssertTrue(tracks.allSatisfy { $0.at(0) == Vector(1, 2, 3, 0) })
    }
}
