// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneScriptDynamicTests: XCTestCase {
    private let size = CGSize(width: 80, height: 40)

    func testDigitStackAndBoundedTextConstruction() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let text = try bindings.textTrack(["value": "saved", "script": """
            function digits(n) {
                if (isNaN(n)) return "invalid";
                var pieces = String(+n).split(""), labels = ["", "I", "II", "III", "IV"];
                var count = 3, output = "";
                while (count--) output = (labels[+pieces.pop()] || "") + output;
                return Array(+pieces.join("") + 1).join("M") + output;
            }
            export function update() {
                const delimiter = "a{.}b";
                return digits(4) + delimiter.substring(delimiter.indexOf("{") + 1, delimiter.lastIndexOf("}"))
                    + digits(2012) + digits("abc");
            }
            """])
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(text.value, "IV.MMIIIinvalid")
        let bad = try Bindings([:], sceneScriptEnabled: true)
        _ = try bad.textTrack(["script": "export function update() {return Array(1000000).join(' ');}"])
        XCTAssertThrowsError(try bad.beginFrame(time: 0, canvas: size, size: size, pointer: nil))
    }

    func testUnassignedShortcutReportsFailureOnlyInsidePointerActions() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let track = try bindings.inLayer(0) {
            try bindings.track(["alpha": ["value": 0, "script": """
                let result = 0;
                export function cursorClick() {
                    engine.openUserShortcut("button");
                    result = engine.openUserShortcut("unassigned") ? 1 : 0.25;
                }
                export function update() { return result; }
                """]], "alpha", .zero)
        }
        let hit = ScriptCursor(world: .zero, local: .zero, inside: true)
        for (time, down) in [(0.0, false), (0.1, true), (0.2, false)] {
            try bindings.advanceScripts(time: time, canvas: size, size: size, pointer: .zero,
                                        spectrum: [], cursorHits: [0: hit], pointerDown: down)
            XCTAssertEqual(track.at(time).x, time == 0.2 ? 0.25 : 0)
        }
        for handler in ["init", "update", "cursorMove", "cursorEnter"] {
            XCTAssertThrowsError(try SceneScriptProgram(
                "export function \(handler)() { engine.openUserShortcut('key'); }"))
        }
    }

    func testTextClonesReceiveSameFrameEditsAndKeepIndependentVisibility() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let script = """
            let clone;
            export function init() {
                clone = thisScene.createLayer({text: "first", color: "0 0 0", alpha: 1,
                    font: thisLayer.font, pointsize: thisLayer.pointsize, perspective: true});
                clone.visible = false;
                thisScene.sortLayer(clone, thisScene.getLayerIndex(thisLayer));
            }
            export function update() {
                clone.text = "copy" + engine.runtime;
                clone.visible = engine.runtime > 0;
                return "main";
            }
            """
        let owner: Object = ["text": ["script": script, "value": "saved"], "font": "Arial", "pointsize": 24]
        let scene = try bindings.expandingLayers(["objects": [owner]])
        let layers = try XCTUnwrap(scene["objects"] as? [Object])
        XCTAssertEqual(layers.count, 2)
        XCTAssertEqual(layers[0]["font"] as? String, "Arial")
        XCTAssertEqual(layers[0]["pointsize"] as? Int, 24)
        try bindings.prepareLayerWrites(in: scene)
        let copy = try bindings.inLayer(0) { try bindings.textTrack(layers[0]["text"]) }
        let visible = try bindings.inLayer(0) { try bindings.layerTrack(layers[0], "visible", .white) }
        let main = try bindings.inLayer(1) { try bindings.textTrack(layers[1]["text"]) }
        bindings.setScriptLayers([visible, Track(.white)].map {
            ScriptLayer(name: "", parent: nil, origin: nil, scale: Track(.white), angles: Track(.zero),
                        size: size, visible: $0, alpha: Track(.white), color: Track(.white))
        })
        for t in [0.0, 1, 0] {
            try bindings.beginFrame(time: t, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(main.value, "main")
            XCTAssertEqual(copy.value, t == 0 ? "copy0" : "copy1")
            XCTAssertEqual(visible.at(t).x, t)
        }
        XCTAssertThrowsError(try SceneScriptProgram(script.replacingOccurrences(of: "font: thisLayer.font",
                                                                                with: "image: 'a.json'")))
    }

    func testControllerCanPositionTrackWithBlankUpdateAcrossTicks() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let driver = """
            export function init() {
                const bar = thisScene.getLayer("progress");
                bar.scale = new Vec3(engine.canvasSize, 1).divide(new Vec3(2, 2, 1));
            }
            export function update() { return thisScene.getLayer("progress").scale.x; }
            """
        try bindings.prepareLayerWrites(in: ["script": driver])
        let scale = try bindings.inLayer(0) {
            try bindings.layerTrack(["scale": ["value": "0 1 1", "script": "export function update(v) {}"]],
                                    "scale", .white, count: 3)
        }
        let result = try bindings.inLayer(1) {
            try bindings.track(["brightness": ["script": driver, "value": 1]], "brightness", .white)
        }
        bindings.setScriptLayers([ScriptLayer(name: "progress", parent: nil, origin: nil, scale: scale,
            angles: Track(.zero), size: size, visible: Track(.white), alpha: Track(.white), color: Track(.white))])
        for t in [0.0, 1, 2, 0] {
            try bindings.beginFrame(time: t, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(scale.at(t).x, 40)
            XCTAssertEqual(scale.at(t).y, 20)
            XCTAssertEqual(scale.at(t).z, 1)
            XCTAssertEqual(result.at(t).x, 40)
        }
    }

    func testLiveParticleHandleBudgetAndRebuildIsolation() throws {
        var pool = ScriptParticlePool()
        let path = "particles/click.json"
        for index in 0..<32 {
            let value = try pool.create(path, time: Double(index), layers: 3)
            guard case .spawnedParticle(let id) = value else { return XCTFail("Missing particle") }
            try pool.sort(id, to: 1, layers: 3)
        }
        XCTAssertEqual(pool.instances.map(\.index), Array((1...32).reversed()))
        XCTAssertThrowsError(try pool.create(path, time: 32, layers: 3))
        var staged = pool
        try staged.remove(1)
        XCTAssertThrowsError(try staged.remove(1))
        XCTAssertEqual(pool.instances.count, 32)
        XCTAssertEqual(staged.instances.count, 31)
        let old = ScriptShared(nil)
        try old.set("bar", .arguments([.layer(3)]))
        try old.set("value", .number(5))
        let updated = ScriptShared(old)
        updated.clearLayerHandles()
        XCTAssertEqual(updated["bar"], .undefined)
        XCTAssertEqual(old["bar"], .arguments([.layer(3)]))
        XCTAssertEqual(updated["value"], .number(5))
    }

    func testOptionalGainWaitsForSliderAndAcceptsZero() throws {
        let script = """
            const tracks = [];
            export function init() {
                thisScene.enumerateLayers().forEach(item => {
                    if (item.name.includes("Music")) tracks.push(item);
                });
            }
            export function update(v) {
                if (engine.runtime == 1) shared.slider = 0;
                if (engine.runtime == 2) shared.slider = 0.75;
                for (let i = 0; i < tracks.length; i++) tracks[i].volume = shared.slider;
                return v;
            }
            """
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        try bindings.prepareLayerWrites(in: ["script": script])
        let volume = try bindings.inLayer(0) { try bindings.layerTrack(["volume": 0.5], "volume", .white) }
        _ = try bindings.inLayer(1) {
            try bindings.track(["alpha": ["value": 1, "script": script]], "alpha", .white)
        }
        bindings.setScriptLayers([ScriptLayer(name: "Music", parent: nil, origin: nil, scale: Track(.white),
            angles: Track(.zero), size: size, visible: Track(.white), alpha: Track(.white),
            color: Track(.white), soundVolume: volume, startsSilent: true)])
        for (time, gain) in [(0.0, 0.5), (1.0, 0), (2.0, 0.75), (0.0, 0.5)] {
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(volume.at(time).x, gain)
        }
    }

    private let pulses = """
        const spark = engine.registerAsset("particles/click.json");
        let active = [], expiry = [];
        function emit() {
            const layer = thisScene.createLayer(spark);
            thisScene.sortLayer(layer, 1);
            layer.origin = input.cursorWorldPosition;
            layer.size = 1.5;
            active.push(layer);
            expiry.push(engine.runtime + 1);
        }
        export function update(v) {
            if (input.cursorLeftDown) emit();
            while (expiry.length > 0 && expiry[0] <= engine.runtime) {
                thisScene.destroyLayer(active.shift());
                expiry.shift();
            }
            return v;
        }
        """

    func testParticleCreationPaintOrderMousePositionLifetimeAndRewind() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appending(path: "particles"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, _ content: Object) throws {
            try JSONSerialization.data(withJSONObject: content).write(to: root.appending(path: path))
        }
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        for (name, color) in [("red", CIColor.red), ("blue", CIColor.blue)] {
            let tile = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
            try context.writePNGRepresentation(of: tile, to: root.appending(path: name + ".png"), format: .RGBA8,
                                               colorSpace: CGColorSpaceCreateDeviceRGB())
            try write(name + ".json", ["passes": [["shader": name == "blue" ? "genericimage" : "genericparticle",
                                                    "textures": [name + ".png"], "blending": "translucent"]]])
        }
        try write("particles/click.json", [
            "material": "red.json", "maxcount": 1,
            "emitter": [["name": "boxrandom", "instantaneous": 1, "rate": 1]],
            "initializer": [["name": "sizerandom", "min": 12, "max": 12],
                            ["name": "lifetimerandom", "min": 3, "max": 3]]
        ])
        let owner: Object = ["image": "blue.json", "size": "80 40", "origin": "40 20",
                             "visible": ["script": pulses, "value": true]]
        let cover: Object = ["image": "blue.json", "size": "4 4", "origin": "20 20"]
        try write("scene.json", ["general": ["orthogonalprojection": ["width": 80, "height": 40]],
                                 "objects": [owner, cover]])
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: root.appending(path: "scene.json")),
                                         sceneScriptEnabled: true, useSavedScriptValues: false)
        XCTAssertEqual(scene.disabledScriptCount, 0)
        func draw(_ time: Double, _ x: Double? = nil) throws -> [UInt8] {
            let frame = try scene.frame(at: time, size: size, pointer: CGPoint(x: x ?? 0.5, y: 0.5), pointerDown: x != nil)
            var bytes = [UInt8](repeating: 0, count: 80 * 4)
            context.render(frame, toBitmap: &bytes, rowBytes: 80 * 4, bounds: CGRect(x: 0, y: 20, width: 80, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return [20, 23, 60].map { bytes[$0 * 4] }
        }
        XCTAssertEqual(try draw(0), [0, 0, 0])
        _ = try draw(0.1, 0.25)
        XCTAssertEqual(try draw(0.2), [0, 255, 0])
        _ = try draw(0.5, 0.75)
        XCTAssertEqual(try draw(0.6), [0, 255, 255])
        XCTAssertEqual(try draw(1.2), [0, 0, 255])
        XCTAssertEqual(try draw(1.5), [0, 0, 0])
        _ = try draw(2, 0.25)
        XCTAssertEqual(try draw(0), [0, 0, 0])
        for path in ["../secret", "particles/../secret.json", "particles//a.json", "https://example.org/a.json"] {
            XCTAssertThrowsError(try SceneScriptProgram(pulses.replacingOccurrences(of: "particles/click.json", with: path)))
        }
    }
}
