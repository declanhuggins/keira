// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneScriptControllerTests: XCTestCase {
    private let size = CGSize(width: 64, height: 32)
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    private func fixture(_ objects: [Object], enabled: Bool = true) throws -> SceneComposition {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let tile = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 12, height: 12))
        try context.writePNGRepresentation(of: tile, to: dir.appending(path: "tile.png"), format: .RGBA8,
                                           colorSpace: CGColorSpaceCreateDeviceRGB())
        let scene: Object = ["general": ["orthogonalprojection": ["width": 64, "height": 32],
                                         "clearcolor": "0 0 0"], "objects": objects]
        let url = dir.appending(path: "scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: url)
        return try SceneComposition(archive: SceneArchive(manifestURL: url), sceneScriptEnabled: enabled,
                                    useSavedScriptValues: true)
    }

    private func pixel(_ scene: SceneComposition, _ time: Double, x: CGFloat = 32, down: Bool = false) throws -> [Int] {
        let image = try scene.frame(at: time, size: size, pointer: CGPoint(x: 0.125, y: 0.5), pointerDown: down)
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: 16, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return pixel.prefix(3).map(Int.init)
    }

    func testClickRevealsHiddenParentAndMovesChildInTheSameFrame() throws {
        let source = """
            export function cursorClick() {
                const group = thisScene.getLayerByID('3');
                group.visible = !group.visible;
                const children = group.getChildren();
                children.forEach((item, i) => {
                    item.color = new Vec3(0, 1, i);
                    item.origin = new Vec3(16, 0, 0);
                });
            }
            """
        let objects: [Object] = [
            ["id": 3, "group": true, "visible": false],
            ["parent": 3, "image": "tile.png"],
            ["image": "tile.png", "origin": "8 16", "alpha": ["value": 1, "script": source]]
        ]
        let scene = try fixture(objects)
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(scene, 0, x: 48, down: true), [0, 0, 0])
        XCTAssertEqual(try pixel(scene, 1, x: 48), [0, 255, 0])
        XCTAssertEqual(try pixel(scene, 2, x: 48), [0, 255, 0])
        try scene.update(properties: ["other": "true"])
        XCTAssertEqual(try pixel(scene, 3, x: 48), [0, 255, 0])
        XCTAssertEqual(try pixel(scene, 0, x: 48), [0, 0, 0])
        let disabled = try fixture(objects, enabled: false)
        XCTAssertEqual(disabled.disabledScriptCount, 1)
        _ = try pixel(disabled, 0, x: 48, down: true)
        XCTAssertEqual(try pixel(disabled, 1, x: 48), [0, 0, 0])
    }

    func testLightAssignmentsAreVisibleToLaterScriptsAndRollbackTogether() throws {
        let writer = """
            export function update(value) {
                const all = thisScene.enumerateLayers();
                const light = all[0];
                if (light.light === ILightLayer.TYPE_SPOT && all.length == 3) {
                    light.intensity += 0.25;
                    thisScene.getLayer('Spot').radius = 35;
                    light.castvolumetrics = true;
                    light.controlpoint = new Vec3(10, 0, 0);
                }
                return value;
            }
            """
        let reader = """
            export function update() {
                const lamp = thisScene.getLayer('Spot');
                if (engine.runtime == 1) return 1 / 0;
                return new Vec3(lamp.intensity, lamp.radius / 35, lamp.castvolumetrics ? lamp.controlpoint.x / 20 : 0);
            }
            """
        let scene = try fixture([
            ["name": "Spot", "light": "lspot", "intensity": 0, "visible": false],
            ["group": true, "alpha": ["value": 1, "script": writer]],
            ["image": "tile.png", "color": ["value": "0 0 0", "script": reader]]
        ])
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(scene, 0), [64, 255, 128])
        XCTAssertThrowsError(try pixel(scene, 1))
        XCTAssertEqual(try pixel(scene, 2), [128, 255, 128])
        XCTAssertEqual(try pixel(scene, 0), [64, 255, 128])
    }

    func testReadOnlyAndInvalidAssignmentsFailBeforePublication() throws {
        for statement in ["const t = thisScene.getLayer(0); t.name = 'new';",
                          "thisScene.getLayer(0).alpha = 10000001;",
                          "thisScene.getLayer(0).scale = new Vec2(1, 2);"] {
            let scene = try fixture([
                ["image": "tile.png"],
                ["group": true, "alpha": ["value": 1, "script": "export function init() { \(statement) }"]]
            ])
            XCTAssertEqual(scene.disabledScriptCount, 0)
            XCTAssertThrowsError(try pixel(scene, 0))
        }
        let source = """
            export function update() {
                // thisLayer.visible = true;
                shared.alpha = "thisScene.getLayer(0).scale = 0";
                return thisLayer.alpha;
            }
            """
        XCTAssertTrue(try SceneScriptProgram.layerAssignments(in: source).isEmpty)
    }

    func testLayerNameMapPreservesIndicesAndPositionsBeforeSiblingInit() throws {
        let source = """
            export function init() {
                thisScene.enumerateLayers().map(entry => entry.name.startsWith('slot') ? entry : null)
                    .forEach((target, index) => {
                        if (target != null) {
                            const delta = target.origin.subtract(thisScene.getLayer('anchor').origin);
                            target.origin = thisLayer.origin;
                            target.origin = target.origin.add(delta);
                            target.color = index == 2 ? new Vec3(0,1,0) : new Vec3(0,0,1);
                        }
                    });
            }
            export function update(v) { return v; }
            """
        let reader = "export function init(v) { return v.add(new Vec3(4,0,0)); }"
        let objects: [Object] = [
            ["group": true, "origin": ["script": source, "value": "24 16 0"]],
            ["group": true, "name": "anchor", "origin": "8 16 0"],
            ["image": "tile.png", "name": "slot A", "origin": ["script": reader, "value": "8 16 0"]],
            ["image": "tile.png", "name": "slot B", "origin": "32 16 0"],
            ["image": "tile.png", "name": "unslotted", "origin": "8 16 0", "color": "1 0 0"]
        ]
        let drawing = try fixture(objects)
        XCTAssertEqual(drawing.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(drawing, 0, x: 8), [255, 0, 0])
        XCTAssertEqual(try pixel(drawing, 0, x: 32), [0, 255, 0])
        XCTAssertEqual(try pixel(drawing, 1, x: 48), [0, 0, 255])
        XCTAssertEqual(try pixel(drawing, 0, x: 32), [0, 255, 0])
        for invalid in ["other", "thisLayer", "entry.name"] {
            XCTAssertThrowsError(try SceneScriptProgram(source.replacingOccurrences(of: "? entry", with: "? " + invalid)))
        }
        let timeline: Object = ["fps": 1, "frames": 1, "mode": "single", "relative": false,
                                "keyframes": [["frame": 0, "value": "8 16 0"], ["frame": 1, "value": "18 16 0"]]]
        var animated = objects
        animated[2]["origin"] = ["value": "8 16 0", "animation": timeline, "script": reader] as Object
        let motion = try fixture(animated)
        XCTAssertEqual(try pixel(motion, 0, x: 32), [0, 255, 0])
        XCTAssertEqual(try pixel(motion, 1, x: 18), [0, 255, 0])
        let late = "export function update() { thisScene.getLayer('slot A').origin = new Vec3(0); }"
        let active = try fixture([objects[2], ["group": true, "alpha": ["value": 1, "script": late]]])
        XCTAssertThrowsError(try pixel(active, 0))
    }

    func testCopiedImagesKeepIndependentScaleAndAudioChannels() throws {
        let visualizer = """
            const items = [];
            const spectrum = engine.registerAudioBuffers(16);
            export function init() {
                for (let i = 0; i < 3; i++) {
                    let copy = thisScene.createLayer(thisLayer);
                    copy.origin = new Vec3(24 + 16*i, 16, 0);
                    copy.scale = thisLayer.scale.add(1,1,1);
                    items.push(copy);
                }
            }
            export function update() {
                items.forEach(item => (item.alpha = 1));
                items.forEach((item, i) => {
                    item.scale = new Vec3(1, spectrum.average[i], 1);
                });
                return false;
            }
            """
        let drawing = try fixture([["image": "tile.png", "scale": "0 0 0",
                                    "visible": ["value": true, "script": visualizer]]])
        XCTAssertEqual(drawing.disabledScriptCount, 0)
        var signal = [Float](repeating: 0, count: 128)
        signal[4] = 1
        signal[68] = 1
        let frame = try drawing.frame(at: 0, size: size, pointer: nil, spectrum: signal)
        for x in [24, 40, 56] {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(frame, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: 16, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            XCTAssertEqual(bytes[0], x == 40 ? 255 : 0)
        }
        for to in ["i < 65", "i < engine.runtime"] {
            XCTAssertThrowsError(try SceneScriptProgram(visualizer.replacingOccurrences(of: "i < 3", with: to)))
        }
    }

    func testNamedImageCopiesUseInitialConfigurationAndHandleMissingTemplates() throws {
        let script = """
            let bars = [];
            let failed = false;
            export function init() {
                let original;
                try {
                    original = thisScene.getLayer('source');
                    if (original == null) return;
                    for (let i = 1; i < 3; i++) {
                        let bar = thisScene.createLayer(thisScene.getInitialLayerConfig(original));
                        bar.origin = new Vec3(original.origin.x + i*16, 16, 0);
                        bar.alpha = 1;
                        bars.push(bar);
                    }
                    original.visible = false;
                } catch (e) { failed = true; return; }
            }
            export function update(value) {
                bars.forEach((bar, i) => {
                    bar.scale = new Vec3(1, engine.runtime > i ? 1 : 0, 1);
                });
                return value;
            }
            """
        let source: Object = ["name": "source", "image": "tile.png", "origin": "8 16 0", "color": "0 1 0"]
        let owner: Object = ["group": true, "visible": ["value": true, "script": script]]
        let drawing = try fixture([source, owner])
        XCTAssertEqual(drawing.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(drawing, 0, x: 8), [0, 0, 0])
        XCTAssertEqual(try pixel(drawing, 1, x: 24), [0, 255, 0])
        XCTAssertEqual(try pixel(drawing, 1, x: 40), [0, 0, 0])
        XCTAssertEqual(try pixel(drawing, 2, x: 40), [0, 255, 0])
        let missing = try fixture([["image": "tile.png"], owner])
        XCTAssertEqual(missing.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(missing, 0), [255, 255, 255])
        let invalid = script.replacingOccurrences(of: "bar.alpha = 1", with: "bar.alpha = 1 / 0")
        let malformed = try fixture([source, ["group": true, "visible": ["value": true, "script": invalid]]])
        XCTAssertThrowsError(try pixel(malformed, 0))
    }

    func testPlaylistIndexesControlOnlyTheRequestedSoundAndGain() throws {
        let source = """
            let tracks = [];
            export function init() {
                thisScene.enumerateLayers().forEach(item => {
                    if (item.name.toLowerCase().includes('.mp3')) tracks.push(item);
                });
                shared.tracks = tracks;
                shared.startSong = startSong;
            }
            export function startSong() { tracks[1].play(); }
            export function update() {
                for (let i = 0; i < tracks.length; i++) {
                    tracks[i].volume = shared.gain;
                    if (engine.runtime > 1 && tracks[i].isPlaying()) tracks[i].pause();
                }
            }
            """
        let caller = """
            export function init() {
                shared.gain = 0.25;
                shared.startSong();
            }
            """
        let objects: [Object] = [["alpha": ["value": 1, "script": caller]],
                                 ["alpha": ["value": 1, "script": source]]]
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        try bindings.prepareLayerWrites(in: ["objects": objects])
        var layers = [ScriptLayer]()
        for index in 0...3 {
            let track = try bindings.inLayer(index) {
                if index < 2 { return try bindings.layerTrack(objects[index], "alpha", .white) }
                return try bindings.layerTrack([:], "volume", .white)
            }
            layers.append(ScriptLayer(name: index < 2 ? "group" : "Song \(index).MP3",
                                      parent: nil, origin: nil, scale: Track(.white), angles: Track(.zero),
                                      size: size, visible: Track(.white), alpha: index < 2 ? track : Track(.white),
                                      color: Track(.white), soundVolume: index < 2 ? nil : track, startsSilent: true))
        }
        bindings.setScriptLayers(layers)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(bindings.scriptSounds(), [3: .play])
        XCTAssertEqual(layers[2].soundVolume?.at(0).x, 0.25)
        try bindings.beginFrame(time: 2, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(bindings.scriptSounds(), [3: .pause])
    }

    func testPlaylistLayerCollectionHelperDeliveryAndWordBoundaries() throws {
        let receiver = """
            let targets = [];
            export function init() {
                shared.highlight = highlight;
                thisScene.enumerateLayers().forEach(item => {
                    if (item.name.toLowerCase().includes('track')) targets.push(item);
                });
            }
            export function highlight() {
                targets.forEach((item, index) => {
                    if (targets.indexOf(item) == index) item.color = new Vec3(0,1,0);
                });
            }
            """
        let caller = "export function init() { shared.highlight(); }"
        let drawing = try fixture([
            ["group": true, "alpha": ["value": 1, "script": caller]],
            ["group": true, "alpha": ["value": 1, "script": receiver]],
            ["image": "tile.png", "name": "Track A", "origin": "32 16 0"]
        ])
        XCTAssertEqual(drawing.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(drawing, 0), [0, 255, 0])
        XCTAssertEqual(try pixel(drawing, 1), [0, 255, 0])
        XCTAssertEqual(try ScriptPlaylist.wrap("one two three", pattern: #".{1,7}(\s|$)"#, budget: ScriptBudget()),
                       .labels(["one two ", "three"]))
        XCTAssertNil(ScriptPlaylist.wrapWidth(".*"))
        XCTAssertNil(ScriptPlaylist.wrapWidth(#".{1,500}(\s|$)"#))
    }

    func testFilteredControllerReportsOnlyEmptySelectionsAndExecutesWhenEnabled() throws {
        let script = """
            let entries = [];
            export function init() {
                thisScene.enumerateLayers().forEach(entry => {
                    if (entry.name.includes('meter') && entry.visible) {
                        entries.push(entry);
                    }
                });
            }
            export function update() {
                entries.forEach(entry => {
                    if (entries.indexOf(entry) == 0) entry.alpha = 0.5;
                });
                shared.opacity = entries[0].alpha;
                thisScene.getLayer('indicator').color = new Vec3(0,1,0);
            }
            """
        func controller(_ source: String, visible: Bool) throws -> SceneComposition {
            try fixture([
                ["group": true, "alpha": ["value": 1, "script": source]],
                ["image": "tile.png", "name": "meter", "origin": "8 16 0",
                 "visible": ["user": "meter", "value": visible] as Object],
                ["image": "tile.png", "name": "indicator", "origin": "32 16 0", "color": "1 0 0"]
            ])
        }
        let hidden = try controller(script, visible: false)
        XCTAssertEqual(hidden.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(hidden, 0), [255, 0, 0])
        XCTAssertEqual(try pixel(hidden, 1), [255, 0, 0])
        XCTAssertEqual(hidden.interruptedScriptHandlerCount, 1)
        try hidden.update(properties: ["meter": "true"])
        XCTAssertEqual(try pixel(hidden, 2), [0, 255, 0])
        XCTAssertEqual(hidden.interruptedScriptHandlerCount, 0)
        try hidden.update(properties: ["meter": "false"])
        _ = try pixel(hidden, 3)
        XCTAssertEqual(hidden.interruptedScriptHandlerCount, 1)
        let enabled = try controller(script, visible: true)
        XCTAssertEqual(try pixel(enabled, 0), [0, 255, 0])
        XCTAssertEqual(enabled.interruptedScriptHandlerCount, 0)
        for replacement in ["entries[1].alpha", "1 / 0"] {
            let invalid = try controller(script.replacingOccurrences(of: "entries[0].alpha", with: replacement),
                                         visible: false)
            XCTAssertThrowsError(try pixel(invalid, 0))
            XCTAssertEqual(invalid.interruptedScriptHandlerCount, 0)
        }
    }

    func testNamedEffectSwitchesIncludeHiddenPassesInAuthoredOrder() throws {
        let script = """
            export function init() {
                thisScene.getLayer("optional sound").stop();
                thisScene.getLayer("target").getEffect("red").visible = true;
            }
            export function update() {
                const target = thisScene.getLayer("target");
                const red = target.getEffect(0);
                if (target.getEffectCount() != 2 || red.name != "red" || target.getEffect(2)) return 1 / 0;
                red.visible = engine.runtime < 1;
                target.getEffect(1).visible = !red.visible;
                return 1;
            }
            """
        func tint(_ name: String, _ color: String) -> Object {
            ["name": name, "file": "effects/tint/effect.json", "visible": false,
             "passes": [["constantshadervalues": ["color": color]]]]
        }
        let objects: [Object] = [
            ["image": "tile.png", "name": "target", "effects": [tint("red", "1 0 0"), tint("blue", "0 0 1")]],
            ["group": true, "alpha": ["value": 1, "script": script]]
        ]
        let scene = try fixture(objects)
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(scene, 0), [255, 0, 0])
        XCTAssertEqual(try pixel(scene, 2), [0, 0, 255])
        XCTAssertEqual(try pixel(scene, 0), [255, 0, 0])
        XCTAssertEqual(try pixel(fixture(objects, enabled: false), 0), [255, 255, 255])
    }

    func testEffectVisibilityBindingWritesItselfAndRollsBackSiblingOnError() throws {
        let script = """
            export function update(value) {
                thisScene.getLayer("target").getEffect("red").visible = engine.runtime < 1;
                if (engine.runtime == 1) {
                    thisLayer.getEffect("blue").visible = true;
                    return 1 / 0;
                }
            }
            """
        let red: Object = ["file": "effects/tint/effect.json", "name": "red",
                           "visible": ["value": false, "script": script],
                           "passes": [["constantshadervalues": ["color": "1 0 0"]]]]
        let blue: Object = ["file": "effects/tint/effect.json", "name": "blue", "visible": false,
                            "passes": [["constantshadervalues": ["color": "0 0 1"]]]]
        let scene = try fixture([["image": "tile.png", "name": "target", "effects": [red, blue]]])
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(scene, 0), [255, 0, 0])
        XCTAssertThrowsError(try pixel(scene, 1))
        XCTAssertEqual(try pixel(scene, 2), [255, 255, 255])
    }

    func testSceneLightingValuesAndClearColorShareTheSameTick() throws {
        let script = """
            export function update() {
                if (!thisScene.bloom && thisScene.clearenabled && thisScene.zoom == 1) {
                    thisScene.ambientcolor = new Vec3(0.25, 0.5, 0);
                    thisScene.skylightcolor = new Vec3(0, 0, 1);
                    thisScene.clearcolor = thisScene.ambientcolor.add(thisScene.skylightcolor);
                }
                return 1;
            }
            """
        let scene = try fixture([["image": "tile.png", "alpha": ["script": script, "value": 1]]])
        XCTAssertEqual(try pixel(scene, 0, x: 2), [64, 128, 255])
    }

    func testAbsentPaletteProducerAndCommentedButtonHandlerDoNotHideArtwork() throws {
        let source = """
            export let __workshopId = '12';
            export function applyUserProperties(p) { thisObject.color = shared.palette; }
            export function update(v) { return shared.palette; }
            """
        let target: Object = ["image": "tile.png", "name": "button",
                              "color": ["value": "1 0 0", "script": source],
                              "visible": ["value": false, "script":
                                "export let __workshopId = '12'; // export function cursorClick() {}"]]
        let controller: Object = ["group": true, "alpha": ["value": 1, "script":
            "export function init() { thisScene.getLayer('button').visible = true; }"]]
        let scene = try fixture([controller, target])
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(scene, 0), [255, 0, 0])
        XCTAssertEqual(try pixel(scene, 1), [255, 0, 0])
        let producer: Object = ["group": true, "alpha": ["value": 1, "script":
            "export function init() { shared.palette = new Vec3(0, 1, 0); }"]]
        let live = try fixture([producer, controller, target])
        XCTAssertEqual(live.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(live, 0), [0, 255, 0])
    }

    func testLayerCanSetSiblingTextAndOverrideAnAnimatedOriginForOneFrame() throws {
        let source = """
            export function init() {
                thisLayer.text = 'Live';
                thisScene.getLayer('tile').origin = new Vec3(32, 16, 0);
            }
            export function update() { return thisLayer.text == 'Live'; }
            """
        let timeline: Object = ["fps": 1, "frames": 1, "mode": "single", "relative": false,
                                "keyframes": [["frame": 0, "value": "12 16 0"], ["frame": 1, "value": "48 16 0"]]]
        let scene = try fixture([
            ["text": "Saved", "origin": "-100 16", "visible": ["value": true, "script": source]],
            ["image": "tile.png", "name": "tile", "origin": ["value": "12 16 0", "animation": timeline] as Object]
        ])
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(scene, 0), [255, 255, 255])
        XCTAssertEqual(try pixel(scene, 1), [0, 0, 0])
        XCTAssertEqual(try pixel(scene, 1, x: 48), [255, 255, 255])
        XCTAssertEqual(try pixel(scene, 0), [255, 255, 255])
    }

    func testParticlePausePreservesOldBirthsAndStopResetsTheRateClock() throws {
        let script = """
            export function init() { thisLayer.pause(); }
            export function update() {
                if (engine.runtime == 1 || engine.runtime == 4 || engine.runtime == 6) thisLayer.play();
                if (engine.runtime == 2) thisLayer.pause();
                if (engine.runtime == 3 || engine.runtime == 5) thisLayer.stop();
                if (engine.runtime == 3) return 1 / 0;
                return thisLayer.isPlaying();
            }
            """
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let visible = try bindings.inLayer(0) {
            try bindings.track(["visible": ["script": script, "value": true]], "visible", .white)
        }
        let rate = try bindings.inLayer(0) {
            try bindings.track(["rate": ["script": "export function update() { return 2; }"]], "rate", .white)
        }
        bindings.setScriptLayers([ScriptLayer(name: "Smoke", parent: nil, origin: nil, scale: Track(.white),
                                               angles: Track(.zero), size: size, visible: visible, alpha: Track(.white),
                                               color: Track(.white), isParticle: true)])
        func tick(_ time: Double) throws {
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil)
        }
        try tick(0)
        XCTAssertNil(bindings.particlePlaybackTime(for: 0, at: 0))
        try tick(1)
        XCTAssertEqual(visible.at(1).x, 1)
        XCTAssertEqual(rate.particleClock?.position, 0)
        try tick(2)
        XCTAssertEqual(visible.at(2).x, 0)
        XCTAssertEqual(bindings.particlePlaybackTime(for: 0, at: 2), 1)
        XCTAssertThrowsError(try tick(3))
        XCTAssertEqual(bindings.particlePlaybackTime(for: 0, at: 3), 2)
        try tick(4)
        let gate = try XCTUnwrap(bindings.particleBirthGate(for: 0))
        XCTAssertTrue(gate(0.99))
        XCTAssertFalse(gate(1))
        XCTAssertFalse(gate(2.99))
        XCTAssertTrue(gate(3))
        XCTAssertEqual(rate.particleClock?.position, 6)
        try tick(5)
        XCTAssertNil(bindings.particlePlaybackTime(for: 0, at: 5))
        XCTAssertNil(rate.particleClock)
        try tick(6)
        XCTAssertEqual(rate.particleClock?.position, 0)
        XCTAssertNil(bindings.particleBirthGate(for: 0))
        try tick(0)
        XCTAssertNil(bindings.particlePlaybackTime(for: 0, at: 0))
    }

    func testSoundVolumeTimelineAndCommandsRollBackAndRewind() throws {
        let script = """
            export function update(value) {
                const music = thisScene.getLayer('Music');
                if (engine.runtime == 1 && !music.isPlaying()) {
                    music.play();
                    music.getAnimation('fade').play();
                }
                if (engine.runtime == 2) { music.stop(); return 1 / 0; }
                if (engine.runtime == 3 && music.isPlaying()) music.pause();
                return value;
            }
            """
        let timeline: Object = ["options": ["name": "fade", "fps": 1, "length": 4, "mode": "single",
                                             "startpaused": true] as Object,
                                "c0": [["frame": 0, "value": 0], ["frame": 4, "value": 1]]]
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let volume = try bindings.inLayer(0) {
            try bindings.layerTrack(["volume": ["value": 0, "script": script, "animation": timeline] as Object],
                                    "volume", .white)
        }
        bindings.setScriptLayers([ScriptLayer(name: "Music", parent: nil, origin: nil, scale: Track(.white),
                                               angles: Track(.zero), size: size, visible: Track(.white),
                                               alpha: Track(.white), color: Track(.white),
                                               soundVolume: volume, startsSilent: true)])
        func tick(_ time: Double) throws {
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil)
        }
        try tick(0)
        XCTAssertTrue(bindings.scriptSounds().isEmpty)
        try tick(1)
        XCTAssertEqual(bindings.scriptSounds(), [0: .play])
        XCTAssertTrue(bindings.scriptSounds().isEmpty)
        XCTAssertThrowsError(try tick(2))
        XCTAssertTrue(bindings.scriptSounds().isEmpty)
        try tick(3)
        XCTAssertEqual(bindings.scriptSounds(), [0: .pause])
        XCTAssertEqual(volume.at(3).x, 0.5, accuracy: 0.001)
        try tick(0)
        XCTAssertEqual(volume.at(0).x, 0)
        XCTAssertEqual(bindings.scriptSounds(), [0: .stop])
        try tick(1)
        XCTAssertEqual(bindings.scriptSounds(), [0: .play])
    }
}
