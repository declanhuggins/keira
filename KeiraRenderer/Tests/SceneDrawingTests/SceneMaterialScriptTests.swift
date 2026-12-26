// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneMaterialScriptTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let source = """
        import * as WEColor from 'WEColor';
        export var scriptProperties = createScriptProperties()
            .addCheckbox({name: 'reactive', label: 'Reactive', value: false}).finish();
        const spectrum = engine.registerAudioBuffers(16);
        export function update(value) {
            if (!scriptProperties.reactive) return value;
            return WEColor.hsv2rgb({x: spectrum.average[0] / 3, y: 1, z: 1});
        }
        """

    private func archive(_ source: String, scrolling: Bool = false, generated: Bool = false,
                         alpha: String? = nil, count: Int = 3) throws -> SceneArchive {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        for name in ["models", "materials", "workshop/234"] {
            try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
        }
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let texture = "workshop/234/tile.png"
        let tile = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 12, height: 12))
        try context.writePNGRepresentation(of: tile, to: root.appending(path: texture), format: .RGBA8,
                                           colorSpace: CGColorSpaceCreateDeviceRGB())
        func write(_ name: String, _ object: Object) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: root.appending(path: name))
        }
        var fields: Object = ["color": ["script": source, "value": "0 0 1",
                                          "scriptproperties": ["reactive": ["user": "on", "value": true]]]]
        if scrolling {
            fields["Bright"] = 1
            fields["Power"] = 1
            fields["Scroll 1 X"] = 0.25
            fields["Scroll 1 Y"] = 0.0
        }
        if let alpha { fields["alpha"] = ["script": alpha, "value": 1] as Object }
        let pass: Object = ["shader": scrolling ? "workshop/234/custom_tint" : "genericimage",
                            "textures": [texture], "blending": "translucent", "constantshadervalues": fields]
        try write("materials/tile.json", ["passes": [pass]])
        try write("models/tile.json", ["material": "materials/tile.json"])
        let base: Object = ["image": texture, "size": "48 16", "origin": "24 8", "color": "0 0 0"]
        var owner: Object = ["image": "models/tile.json", "origin": "8 8", "size": "12 12"]
        if generated {
            owner["visible"] = ["script": """
                const copies = [];
                export function init() {
                    copies.push(thisLayer);
                    const anchor = thisScene.getLayerIndex(thisLayer);
                    for (let i = 1; i < \(count); ++i) {
                        const image = thisScene.createLayer('models/tile.json');
                        thisScene.sortLayer(image, anchor);
                        copies.push(image);
                    }
                    for (let i = 0; i < copies.length; ++i) {
                        let image = copies[i];
                        image.origin = new Vec3(8 + i * 16, 8, 0);
                    }
                }
                """, "value": true] as Object
        }
        let general: Object = ["orthogonalprojection": ["width": 48, "height": 16]]
        try write("scene.json", ["general": general, "objects": [base, owner]])
        return try SceneArchive(manifestURL: root.appending(path: "scene.json"))
    }

    private func pixel(_ scene: SceneComposition, _ time: Double, level: Float = 0, x: Int = 8) throws -> [UInt8] {
        let frame = try scene.frame(at: time, size: CGSize(width: 48, height: 16), pointer: nil,
                                    spectrum: Array(repeating: level, count: 128))
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(frame, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: 8, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return Array(bytes.prefix(3))
    }

    func testStrictVariantChangesCountOnlyCurrentlyReferencedMaterialScripts() throws {
        let resources = SceneResources(try archive(source), sceneScriptEnabled: true)
        let enabled = try Bindings([:], sceneScriptEnabled: true)
        _ = try resources.material("models/tile.json", bindings: enabled, imageLayer: true)
        try resources.validateMaterialScripts(enabled)
        XCTAssertEqual(resources.materialScriptCount, 1)
        let empty = try Bindings([:], sceneScriptEnabled: true)
        try resources.withStagedCaches { try resources.validateMaterialScripts(empty) }
        XCTAssertEqual(resources.materialScriptCount, 0)
        XCTAssertThrowsError(try resources.withStagedCaches {
            _ = try resources.json("materials/tile.json")
            try resources.validateMaterialScripts(empty)
        })
        XCTAssertEqual(resources.materialScriptCount, 0)
        try resources.withStagedCaches {
            _ = try resources.material("models/tile.json", bindings: empty, imageLayer: true)
            try resources.validateMaterialScripts(empty)
        }
        XCTAssertEqual(resources.materialScriptCount, 1)
    }

    func testGeneratedBarsShareLiveScrollingTintAndRespectOptIn() throws {
        let input = try archive(source, scrolling: true, generated: true)
        let scene = try SceneComposition(archive: input, sceneScriptEnabled: true, useSavedScriptValues: true)
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertTrue(scene.usesSpectrum)
        for x in [8, 24, 40] {
            XCTAssertEqual(try pixel(scene, 0, x: x), [255, 0, 0])
            XCTAssertEqual(try pixel(scene, 1, level: 1, x: x), [0, 255, 0])
        }
        let disabled = try SceneComposition(archive: input, useSavedScriptValues: true)
        XCTAssertEqual(disabled.disabledScriptCount, 2)
        XCTAssertFalse(disabled.usesSpectrum)
        XCTAssertEqual(try pixel(disabled, 0, level: 1), [0, 0, 255])
    }

    func testSolidScrollingBarsKeepLiveColorWithoutAccumulatingIntermediatePasses() throws {
        let input = try archive(source, scrolling: true, generated: true, count: 64)
        let scene = try SceneComposition(archive: input, sceneScriptEnabled: true, useSavedScriptValues: true)
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(scene, 0), [255, 0, 0])
        XCTAssertEqual(try pixel(scene, 1, level: 1), [0, 255, 0])
    }

    func testGenericColorAlphaAndFailedFrameRollback() throws {
        let alpha = """
            let count = 0;
            export function update() {
                count++;
                if (engine.runtime == 1) return 1 / 0;
                return count == 2 ? 0 : 1;
            }
            """
        let input = try archive(source, alpha: alpha)
        let scene = try SceneComposition(archive: input, sceneScriptEnabled: true)
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertFalse(scene.isStatic)
        XCTAssertEqual(try pixel(scene, 0), [255, 0, 0])
        XCTAssertThrowsError(try pixel(scene, 1))
        XCTAssertEqual(try pixel(scene, 2, level: 1), [0, 0, 0])
        XCTAssertEqual(try pixel(scene, 3, level: 1), [0, 255, 0])
        try scene.update(properties: ["on": "false"])
        XCTAssertEqual(try pixel(scene, 0), [0, 0, 255])
    }

    func testLayerAndSharedOperationsRemainUnsupportedOnMaterials() throws {
        for op in ["thisLayer.alpha = 0", "shared.foo = 1", "localStorage.set('preset', value)"] {
            let input = try archive("export function update(value) { \(op); return value; }")
            XCTAssertThrowsError(try SceneComposition(archive: input, sceneScriptEnabled: true))
            let scene = try SceneComposition(archive: input, sceneScriptEnabled: true, useSavedScriptValues: true)
            XCTAssertEqual(scene.disabledScriptCount, 1)
            XCTAssertEqual(try pixel(scene, 0), [0, 0, 255])
        }
    }

    func testMaterialScriptsShareTheOrdinarySourceAndBindingLimits() throws {
        func load(_ count: Int, bytes: Int) throws {
            let bindings = try Bindings([:], sceneScriptEnabled: true)
            let statement = "export function update(v) { return v; } //"
            let inline = statement + String(repeating: "x", count: bytes - statement.utf8.count)
            let object: Object = ["alpha": ["script": inline, "value": 1] as Object]
            for _ in 0..<count { _ = try bindings.track(object, "alpha", .white) }
            let input = ScriptMaterialInput(key: .init(path: "materials/tile.json", field: "color"),
                                            name: "color", source: source, binding: ["value": "0 1 0"])
            for _ in 0..<64 { _ = try bindings.materialTrack(input) }
            XCTAssertEqual(bindings.materialScriptCount, 1)
            try bindings.validateScripts(in: ["objects": Array(repeating: object, count: count)])
        }
        XCTAssertNoThrow(try load(63, bytes: 100))
        XCTAssertThrowsError(try load(64, bytes: 100)) { error in
            guard case SceneDrawingError.budget("SceneScript bindings") = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try load(8, bytes: 16_384)) { error in
            guard case SceneDrawingError.budget("SceneScript document") = error else { return XCTFail("\(error)") }
        }
    }
}
