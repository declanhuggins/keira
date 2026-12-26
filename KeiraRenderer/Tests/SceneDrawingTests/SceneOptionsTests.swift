// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
@testable import SceneDrawing
import XCTest

final class SceneOptionsTests: XCTestCase {
    private func group(_ id: Int, _ token: String) -> Object {
        ["id": id, "empty": true, "visible": ["user": ["name": "choice", "condition": token],
                                              "value": token == "first"]]
    }

    private func options() -> [Object] {
        var objects = [Object]()
        for (index, token) in ["first", "second", "missing"].enumerated() {
            let id = index * 100
            let image = ["red.png", "blue.png", "absent.png"][index]
            for offset in 1...49 {
                objects.append(["image": image, "id": id + offset, "parent": id, "size": "16 16",
                                "alpha": ["value": 1, "script": "intentionally invalid source"]])
            }
            objects.append(group(id, token))
        }
        return objects
    }

    func testChoiceChangesRebuildFromOriginalDataAndRollBackFailures() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        for (file, color) in [("red.png", CIColor.red), ("blue.png", .blue)] {
            try context.writePNGRepresentation(of: CIImage(color: color).cropped(to: frame),
                                               to: directory.appendingPathComponent(file), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        }
        let path = directory.appendingPathComponent("scene.json")
        let materials = directory.appendingPathComponent("materials")
        try FileManager.default.createDirectory(at: materials, withIntermediateDirectories: false)
        let badMaterial: Object = ["passes": [["shader": "genericimage2", "textures": ["absent.png"],
            "constantshadervalues": ["alpha": ["script": "disabled", "value": 1]]]]]
        try JSONSerialization.data(withJSONObject: badMaterial).write(to: materials.appendingPathComponent("bad.json"))
        try JSONSerialization.data(withJSONObject: ["material": "materials/bad.json"])
            .write(to: directory.appendingPathComponent("missing.json"))
        var records = options()
        records[100]["image"] = "missing.json"
        let bytes = try JSONSerialization.data(withJSONObject: ["objects": records])
        try bytes.write(to: path)
        let archive = try SceneArchive(manifestURL: path)
        XCTAssertThrowsError(try SceneComposition(archive: archive))
        XCTAssertThrowsError(try SceneComposition(archive: archive, sceneScriptEnabled: true, useSavedScriptValues: true))
        let scene = try SceneComposition(archive: archive, useSavedScriptValues: true)
        func color() throws -> [UInt8] {
            let image = try scene.frame(at: 0, size: frame.size, pointer: nil)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return pixel
        }
        XCTAssertEqual(scene.disabledScriptCount, 49)
        XCTAssertEqual(try color(), [255, 0, 0, 255])
        try scene.update(properties: ["choice": "second"])
        XCTAssertEqual(try color(), [0, 0, 255, 255])
        XCTAssertThrowsError(try scene.update(properties: ["choice": "missing"]))
        XCTAssertEqual(try color(), [0, 0, 255, 255])
        XCTAssertEqual(scene.disabledScriptCount, 49)
        try scene.update(properties: [:])
        XCTAssertEqual(try color(), [255, 0, 0, 255])
    }

    func testOptionSoundKeepsAncestorsAndRootSentinel() throws {
        var objects = options()
        objects[149]["parent"] = -1
        objects[120] = ["id": 221, "sound": "silent.wav", "startsilent": true, "parent": 222]
        objects[121] = ["id": 222, "empty": true, "parent": 200]
        let variant = try SceneOptions(objects, bindings: Bindings(["choice": "first"]))
        let ids = variant.selected.compactMap { $0["id"] as? Int }
        XCTAssertEqual(Array(ids.suffix(3)), [221, 222, 200])
        XCTAssertEqual(ids.count, 53)
    }

    func testOptedInVariantsKeepLiveScriptsWhenRebuilt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("scene.json")
        let source = "export function update() { return 'Day ' + [':'] + 7; }"
        var records = [Object]()
        for (index, token) in ["first", "second", "missing"].enumerated() {
            let id = index * 100
            records.append(group(id, token))
            for offset in 1...43 {
                var layer: Object = ["id": id + offset, "parent": id,
                                     "text": ["script": source, "value": "saved"]]
                if offset <= index + 1 {
                    layer["visible"] = ["script": "export function cursorWheel() {}", "value": true]
                }
                records.append(layer)
            }
        }
        try JSONSerialization.data(withJSONObject: ["objects": records]).write(to: path)
        let archive = try SceneArchive(manifestURL: path)
        XCTAssertThrowsError(try SceneComposition(archive: archive, sceneScriptEnabled: true))
        let scene = try SceneComposition(archive: archive, sceneScriptEnabled: true, useSavedScriptValues: true)
        XCTAssertEqual(scene.disabledScriptCount, 1)
        try scene.update(properties: ["choice": "second"])
        XCTAssertEqual(scene.disabledScriptCount, 2)
        XCTAssertFalse(scene.isStatic)

        // The ordinary live binding in the first option can be compiled
        // strictly. A property update must keep the same strict policy.
        records[1].removeValue(forKey: "visible")
        try JSONSerialization.data(withJSONObject: ["objects": records]).write(to: path)
        let strict = try SceneComposition(archive: SceneArchive(manifestURL: path), sceneScriptEnabled: true)
        XCTAssertThrowsError(try strict.update(properties: ["choice": "second"]))
        XCTAssertEqual(strict.disabledScriptCount, 0)
        try strict.update(properties: ["choice": "first"])
        XCTAssertFalse(strict.isStatic)
    }

    func testUnsupportedBindingFallbackPreservesControlsClockAndBudgets() throws {
        let bindings = try Bindings(["choice": "second"], sceneScriptEnabled: true)
        let source = "export function update() { return 5 + [':'] + 7; }"
        let visible: Object = ["script": "export function cursorWheel() {}", "value": true,
                               "user": ["name": "choice", "condition": "first"]]
        let layer: Object = ["visible": visible, "text": ["script": source, "value": "saved"]]
        let particles: Object = ["particle": "particles/test.json",
                                 "instanceoverride": ["rate": ["value": 1.5, "script": source]]]
        var disabled = 0
        func parse(_ layers: [Object]) throws -> Object {
            let data = try JSONSerialization.data(withJSONObject: ["objects": layers])
            return try document(data, limit: 8_388_608, sceneScriptEnabled: true,
                                selecting: bindings, onDisabledScript: { disabled += 1 })
        }
        let live: Object = ["visible": ["script": "export function update() { return true; }", "value": false]]
        let unknown: Object = ["script": String(repeating: "x", count: 149_527), "value": true]
        XCTAssertThrowsError(try parse([["visible": unknown]]))
        let scene = try parse([layer, particles, live])
        let records = try XCTUnwrap(scene["objects"] as? [Object])
        XCTAssertEqual(disabled, 2)
        XCTAssertEqual(try bindings.scalar(records[0], "visible"), 0)
        let overrides = try XCTUnwrap(records[1]["instanceoverride"] as? Object)
        XCTAssertEqual(try bindings.scalar(overrides, "rate"), 1.5)
        let label = try bindings.textTrack(records[0]["text"])
        let visibility = try bindings.track(records[2], "visible", .zero)
        try bindings.validateScripts(in: scene)
        try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
        XCTAssertEqual(label.value, "5:7")
        XCTAssertEqual(visibility.at(0).x, 1)
        XCTAssertThrowsError(try parse(Array(repeating: particles, count: 65)))
        XCTAssertThrowsError(try parse([["visible": ["script": String(repeating: "x", count: 16_385), "value": true]]]))
    }

    func testAllBranchesValidateWithActiveGraphAndScriptCaps() throws {
        let bindings = try Bindings([:])
        func validate(_ objects: [Object]) throws {
            let bytes = try JSONSerialization.data(withJSONObject: ["objects": objects])
            _ = try document(bytes, limit: 8_388_608, selecting: bindings, onDisabledScript: {})
        }
        let base = options()
        try validate(base)
        var invalid = base
        invalid[120]["alpha"] = ["script": String(repeating: "x", count: 16_385)]
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        invalid[120]["parent"] = 221
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        invalid[120]["id"] = 1
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        for i in 0..<20 { invalid[i]["color"] = ["script": "x"] }
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        for i in 50..<70 { invalid[i]["color"] = ["script": "x"] }
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        for i in invalid.indices { invalid[i].removeValue(forKey: "visible") }
        XCTAssertThrowsError(try validate(invalid))
        XCTAssertThrowsError(try SceneOptions(Array(repeating: [:], count: 513), bindings: bindings))
    }

    func testMissingMediaWritersOnlyReplaceDirectColorAndEmptyQueuedText() throws {
        let media = """
            export function mediaPropertiesChanged(event) {
                shared.label = event.title;
                shared.theme = event.color;
            }
            """
        let writer: Object = ["visible": ["script": media, "value": true]]
        let tint = """
            export function applyUserProperties(p) { thisLayer.color = shared.theme; }
            export function update(c) { return shared.theme; }
            """
        let queue = """
            // A comment mentioning shared.anotherKey is not a dependency.
            let next = "";
            export function init() { return ""; }
            export function update(caption) {
                let title = shared.label;
                if (typeof title === 'string' || title instanceof String) { next = title; }
                caption = next.slice(0, caption.length + 1);
                return caption;
            }
            """
        func check(_ color: String, _ text: String, live: Bool = false) throws -> Int {
            let reader: Object = ["color": ["script": color, "value": "1 0 0"],
                                  "text": ["script": text, "value": "Unknown"]]
            var objects = [writer, reader]
            if live {
                let source = """
                    export function update(v) {
                        shared.theme = new Vec3(0, 0, 1);
                        shared.label = 'Ready';
                        return v;
                    }
                    """
                objects.append(["alpha": ["script": source, "value": 1]])
            }
            var skipped = 0
            let data = try JSONSerialization.data(withJSONObject: ["objects": objects])
            _ = try document(data, limit: 8_388_608, sceneScriptEnabled: true, onDisabledScript: { skipped += 1 })
            return skipped
        }
        XCTAssertEqual(try check(tint, queue), 3)
        XCTAssertEqual(try check(tint, queue, live: true), 1)
        let defaultTint = tint.replacingOccurrences(of: "return shared.theme", with: "return shared.theme || c")
        let defaultText = queue.replacingOccurrences(of: "next = title; }", with: "next = title; } else { next = 'Ready'; }")
        XCTAssertEqual(try check(defaultTint, defaultText), 1)
        XCTAssertThrowsError(try check(tint, queue + String(repeating: ";", count: 2048)))
    }

    func testMediaCallbacksKeepIndependentUpdatesAndRejectUnknownTargets() throws {
        let media = "export function mediaThumbnailChanged(event) { shared.tint = event.unsupportedColor; }"
        let reader = "export function update() { return new Vec3(shared.tint.x, 0, 0); }"
        let layer: Object = ["color": ["value": "0 1 0", "script": reader],
                             "text": ["value": "Artist", "script": "export function mediaPropertiesChanged(event) {}"],
                             "effects": [["visible": ["value": true, "script": media],
                                          "passes": [["constantshadervalues": ["alpha": ["value": 0.4, "script": media]]]]]]]
        var skipped = 0
        func selected(_ layers: [Object]) throws -> [Object] {
            let data = try JSONSerialization.data(withJSONObject: ["objects": layers])
            let scene = try document(data, limit: 8_388_608, sceneScriptEnabled: true,
                                     onDisabledScript: { skipped += 1 })
            return try XCTUnwrap(scene["objects"] as? [Object])
        }
        let saved = try selected([layer])
        XCTAssertEqual(skipped, 4)
        XCTAssertEqual(try Bindings([:]).textTrack(saved[0]["text"]).value, "Artist")
        let live: Object = ["alpha": ["value": 1, "script":
            "export function update() { shared.tint = new Vec3(1, 0, 0); return 1; }"]]
        skipped = 0
        let both = try selected([live, layer])
        XCTAssertEqual(skipped, 3)
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        _ = try bindings.track(both[0], "alpha", .zero)
        let tint = try bindings.track(both[1], "color", .zero, count: 3)
        try bindings.validateScripts(in: ["objects": both])
        try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
        XCTAssertEqual(tint.at(0).x, 1)

        let untracked = try selected([["metadata": ["value": 1, "script": media]]])
        let strict = try Bindings([:], sceneScriptEnabled: true)
        XCTAssertThrowsError(try strict.validateScripts(in: ["objects": untracked]))
        let invalid = try selected([["text": ["value": "old", "script": "export function update() { eval(); }"]]])
        XCTAssertThrowsError(try strict.textTrack(invalid[0]["text"]))
    }

    func testMissingMixerLaneWithLiveFactorOnlyUsesSavedValueForUnconditionalReads() throws {
        let writer: Object = ["visible": ["value": true, "script":
            "export function mediaThumbnailChanged(event) { shared.theme = event.unsupportedColor; }"]]
        let factor: Object = ["alpha": ["value": 1, "script":
            "export function init(v) { shared.factor = 0.5; return v; }"]]
        let mixer = """
            export function update(c) {
                const amount = Math.abs(shared.theme.x * shared.factor);
                return new Vec3(amount);
            }
            """
        let fallback: Object = ["color": ["value": "1 0 0", "script": mixer]]
        let guarded: Object = ["color": ["value": "0 1 0", "script":
            "export function update(c) { return shared.theme && shared.theme.x ? new Vec3(1) : c; }"]]
        let data = try JSONSerialization.data(withJSONObject: ["objects": [writer, factor, fallback, guarded]])
        var skipped = 0
        let scene = try document(data, limit: 1_048_576, sceneScriptEnabled: true,
                                 onDisabledScript: { skipped += 1 })
        let objects = try XCTUnwrap(scene["objects"] as? [Object])
        XCTAssertEqual(skipped, 2)
        XCTAssertNil((objects[2]["color"] as? Object)?["script"])
        XCTAssertNotNil((objects[3]["color"] as? Object)?["script"])
    }

    func testUnsupportedArrayFallbackStopsAtFirstUnsupportedTokenAndNeverExecutes() throws {
        func parse(_ source: String, saved: Bool = true) throws -> Int {
            var binding: Object = ["script": source]
            if saved { binding["value"] = 0.5 }
            let data = try JSONSerialization.data(withJSONObject: ["objects": [["alpha": binding]]])
            var skipped = 0
            let scene = try document(data, limit: 1_048_576, sceneScriptEnabled: true,
                                     onDisabledScript: { skipped += 1 })
            let layer = try XCTUnwrap((scene["objects"] as? [Object])?.first)
            let bindings = try Bindings([:], sceneScriptEnabled: true)
            let alpha = try bindings.track(layer, "alpha", .white)
            try bindings.validateScripts(in: scene)
            try bindings.beginFrame(time: 1, canvas: .zero, size: .zero, pointer: nil)
            XCTAssertEqual(alpha.at(1).x, 0.5)
            return skipped
        }
        let suffix = String(repeating: ";", count: 2048)
        let array = "var history = [0, 0]; export function update() { return 1 / 0; }"
        XCTAssertEqual(try parse(array + suffix), 1)
        XCTAssertEqual(try parse("let tracks = [[], []]; export function update() { return 1; }"), 1)
        XCTAssertEqual(try parse("let a = []; export function update() { a[0] += 1; return 1; }"), 1)
        XCTAssertEqual(try parse("""
            // var tracks = [0];
            let labels = ["const tracks = [1];", "ok"];
            export function update(v) { return labels[1] == "ok" ? v : 0; }
            """), 0)
        XCTAssertThrowsError(try parse(array, saved: false))
        XCTAssertThrowsError(try parse(suffix + array))
        XCTAssertThrowsError(try parse("// var a = [0];\n" + suffix + array))
        XCTAssertThrowsError(try parse("let label = 'var a = [0];';" + suffix))
        XCTAssertThrowsError(try parse(array + String(repeating: " ", count: 16_384)))
        XCTAssertThrowsError(try SceneScriptProgram(array + suffix))
    }

    func testDynamicLayerGeneratorRequiresExplicitSavedBindingAndBoundedTokens() throws {
        let placement = String(repeating: "1 + ", count: 80) + "1"
        let call = "thisScene.createLayer('models/bar.json');"
        func parse(_ source: String, saved: Bool = true) throws -> Int {
            var binding: Object = ["script": source]
            if saved { binding["value"] = true }
            let data = try JSONSerialization.data(withJSONObject: ["objects": [["visible": binding]]])
            var skipped = 0
            let scene = try document(data, limit: 1_048_576, sceneScriptEnabled: true,
                                     onDisabledScript: { skipped += 1 })
            let object = try XCTUnwrap((scene["objects"] as? [Object])?.first)
            let bindings = try Bindings([:], sceneScriptEnabled: true)
            let visible = try bindings.track(object, "visible", .zero)
            try bindings.validateScripts(in: scene)
            try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
            XCTAssertEqual(visible.at(0).x, 1)
            return skipped
        }
        let source = "export function init() { let x = \(placement); \(call) }"
        XCTAssertEqual(try parse(source), 1)
        XCTAssertThrowsError(try parse(source, saved: false))
        XCTAssertThrowsError(try parse(source + String(repeating: ";", count: 2048)))
        XCTAssertThrowsError(try parse("export function init() { let x = \(placement); /* \(call) */ }"))
        XCTAssertEqual(try parse("let note = \"\(call)\"; export function update(v) { return v; }"), 0)
    }

    func testEditorMetadataOnlyScriptLeavesSavedValueUntouched() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let metadata = "'use strict'; export let __workshopId = '123'; /* export function update() {} */"
        let track = try bindings.track(["alpha": ["value": 0.75, "script": metadata]], "alpha", .zero)
        try bindings.beginFrame(time: 1, canvas: .zero, size: .zero, pointer: nil)
        XCTAssertEqual(track.at(1).x, 0.75)
        XCTAssertThrowsError(try SceneScriptProgram(metadata + " var other = 1;"))
        XCTAssertThrowsError(try SceneScriptProgram("export let __workshopId = engine.runtime;"))
    }
}

extension SceneOptionsTests {
    func testInterleavedFlatImagesOnlyShareTheModelBudgetAfterValidation() throws {
        let plane: Object = ["image": "leaf.json", "size": "12 10", "castshadow": false,
                             "parallaxDepth": "0.1 0.2", "effects": [["file": "tint"]]]
        let records = [plane] + Array(repeating: Object(), count: SceneOptions.objectLimit - 1) + [plane]
        XCTAssertNoThrow(try SceneOptions.checkModels(records) { _ in true })
        XCTAssertThrowsError(try SceneOptions.checkModels(records) { $0 != 0 })
        XCTAssertThrowsError(try SceneOptions.checkModels(records + [[:]]) { _ in true })
    }

    func testCompactLayerTableNeedsCompleteSavedValuesAboveLiveBindingLimit() throws {
        let script = "export function update() { return 1 / 0; }"
        let layers: [Object] = (0..<65).map { ["id": $0, "alpha": ["script": script, "value": 0.5]] }
        var disabled = 0
        func parse(_ items: [Object], enabled: Bool = true, fallback: Bool = true) throws -> [Object] {
            let json = try JSONSerialization.data(withJSONObject: ["objects": items])
            let bindings = try Bindings([:], sceneScriptEnabled: enabled)
            let count: (() -> Void)? = fallback ? { disabled += 1 } : nil
            let result = try document(json, limit: 1_048_576, sceneScriptEnabled: enabled,
                                      selecting: bindings, onDisabledScript: count)
            return try XCTUnwrap(result["objects"] as? [Object])
        }
        XCTAssertThrowsError(try parse(layers, fallback: false))
        for enabled in [true, false] {
            disabled = 0
            let values = try parse(layers, enabled: enabled)
            XCTAssertEqual(disabled, 65)
            XCTAssertNil((values[0]["alpha"] as? Object)?["script"])
            XCTAssertEqual(try Bindings([:]).scalar(values[64], "alpha"), 0.5)
            var edited = layers
            edited[0]["alpha"] = ["script": script]
            XCTAssertThrowsError(try parse(edited, enabled: enabled))
            edited[0]["alpha"] = ["script": String(repeating: "x", count: 16_385), "value": 1]
            XCTAssertThrowsError(try parse(edited, enabled: enabled))
            XCTAssertThrowsError(try parse(layers + [layers[0]], enabled: enabled))
            let tooLarge = (0..<65).map { ["id": $0, "alpha": ["script": String(repeating: "x", count: 2048),
                                                                 "value": 1]] as Object }
            XCTAssertThrowsError(try parse(tooLarge, enabled: enabled))
        }
    }

    func testDenseImageRunsOnlyUseSavedBindingsAfterTheLiveBudget() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        try context.writePNGRepresentation(of: CIImage(color: .red).cropped(to: rect),
                                           to: directory.appendingPathComponent("button.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let url = directory.appendingPathComponent("scene.json")
        var records = (0..<199).map { index -> Object in
            ["id": index, "image": "button.png", "size": "16 16", "origin": "8 8 0", "castshadow": false,
             "alpha": ["value": 1, "script": "export function update() { return 1 / 0; }"]]
        }
        records[0]["visible"] = ["value": true, "script": String(repeating: "x", count: 56_540)]
        func load(_ enabled: Bool, fallback: Bool = true) throws -> SceneComposition {
            try JSONSerialization.data(withJSONObject: ["objects": records]).write(to: url)
            return try SceneComposition(archive: SceneArchive(manifestURL: url), sceneScriptEnabled: enabled,
                                        useSavedScriptValues: fallback)
        }
        XCTAssertThrowsError(try load(true, fallback: false))
        for enabled in [false, true] {
            let scene = try load(enabled)
            XCTAssertEqual(scene.disabledScriptCount, 200)
            try scene.update(properties: [:])
            XCTAssertEqual(scene.disabledScriptCount, 200)
            XCTAssertEqual(try scene.frame(at: 0, size: rect.size, pointer: nil).extent, rect)
        }
        let first = records[0]
        records[0]["alpha"] = ["script": "no saved value"]
        XCTAssertThrowsError(try load(true))
        records[0] = first
        records[0]["visible"] = ["script": String(repeating: "x", count: 65_537), "value": true]
        XCTAssertThrowsError(try load(false))
        records[0] = first
        for i in 1...2 { records[i]["visible"] = first["visible"] }
        XCTAssertThrowsError(try load(true))
        records = (0...256).map { ["id": $0, "image": "button.png", "size": "16 16", "castshadow": false] }
        XCTAssertThrowsError(try load(false))
        records = (0...128).map { ["id": $0, "image": "button.png", "size": "16 16", "castshadow": false, "effects": []] }
        XCTAssertThrowsError(try load(false))
    }
}

extension SceneOptionsTests {
    func testOverlayInitializationOnlySuppliesUnconditionalDirectReadsWithPermission() throws {
        let declarations = """
            export function init(value) { reset(); return value; }
            function reset() {
                shared.label = '';
                // shared.keep = 0;
                shared.hidden = 0;
                if (false) { shared.alternate = 0; }
                shared.repeat = 0;
                shared.repeat = 1;
            }
            """
        let padding = String(repeating: " ", count: 16_384)
        func sample(_ enabled: Bool, controller: String = declarations) throws -> [Object] {
            var layers: [Object] = [
                ["visible": ["script": controller + padding, "value": true]],
                ["text": ["script": "export function update(v) { return shared.label; }", "value": "saved"]],
                ["alpha": ["script": "export function update(v) { v = shared.hidden; return v; }", "value": 1]]
            ]
            for read in ["shared.hidden + 1", "shared.keep", "shared.alternate", "shared.repeat"] {
                layers.append(["alpha": ["script": "export function update(v) { return \(read); }", "value": 1]])
            }
            for i in layers.indices { layers[i]["id"] = i }
            for id in layers.count..<140 {
                layers.append(["id": id, "image": "icon.png", "size": "8 8", "castshadow": false])
            }
            let data = try JSONSerialization.data(withJSONObject: ["objects": layers])
            var skipped = 0
            let result = try document(data, limit: 1_048_576, sceneScriptEnabled: enabled,
                                      selecting: Bindings([:]), onDisabledScript: { skipped += 1 })
            XCTAssertEqual(skipped, 7)
            return try XCTUnwrap(result["objects"] as? [Object])
        }
        let active = try sample(true)
        XCTAssertEqual((active[1]["text"] as? Object)?["value"] as? String, "")
        XCTAssertEqual((active[2]["alpha"] as? Object)?["value"] as? Double, 0)
        for i in 3...6 { XCTAssertEqual((active[i]["alpha"] as? Object)?["value"] as? Int, 1) }
        let other = declarations.replacingOccurrences(of: "reset();", with: "if (false) reset();")
        for saved in [try sample(false), try sample(true, controller: other)] {
            XCTAssertEqual((saved[1]["text"] as? Object)?["value"] as? String, "saved")
            XCTAssertEqual((saved[2]["alpha"] as? Object)?["value"] as? Int, 1)
        }
    }
}
