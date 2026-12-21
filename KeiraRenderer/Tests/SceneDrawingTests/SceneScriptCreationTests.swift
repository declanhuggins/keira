// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneScriptCreationTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let source = """
        export let __workshopId = '123';
        export var scriptProperties = createScriptProperties()
            .addSlider({name:'spacing', label:'Step', value:12, min:1, max:30}).finish();
        const images = [];
        const sound = engine.registerAudioBuffers(64);
        export function init() {
            images.push(thisLayer);
            const position = thisScene.getLayerIndex(thisLayer);
            for (var j = 1; j < 3; j++) {
                const copy = thisScene.createLayer('models/stripe.json');
                copy.alignment = 'bottom';
                thisScene.sortLayer(copy, position);
                copy.parallaxDepth = new Vec2(0,0);
                images.push(copy);
            }
            for (j = 0; j < images.length; j++) {
                let item = images[j];
                item.origin = new Vec3(8 + j * scriptProperties.spacing, 12, 0);
                item.color = new Vec3(j == 0 ? 1 : 0, j == 1 ? 1 : 0, j == 2 ? 1 : 0);
            }
        }
        export function update() {
            for (let k = 1; k < images.length; k++) {
                const item = images[k];
                item.scale = new Vec3(1, 1 + sound.average[k], 1);
                if (engine.runtime > 1) item.origin = new Vec3(32, 12, 0);
            }
            return thisScene.getLayerCount() == 3 && thisScene.getLayerIndex(thisLayer) == 2;
        }
        """

    private func scene(_ script: String, enabled: Bool = true) throws -> SceneComposition {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let model = "models/workshop/123/stripe.json"
        let url = root.appending(path: model)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let tile = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try context.writePNGRepresentation(of: tile, to: root.appending(path: "tile.png"), format: .RGBA8,
                                           colorSpace: CGColorSpaceCreateDeviceRGB())
        let pass: Object = ["shader": "genericimage", "textures": ["tile.png"], "blending": "translucent"]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]]).write(to: url)
        let visible: Object = ["value": true, "script": script,
                               "scriptproperties": ["spacing": ["user": "gap", "value": 16]]]
        let owner: Object = ["image": model, "origin": "8 12", "size": "8 8", "visible": visible]
        let scene: Object = ["general": ["orthogonalprojection": ["width": 64, "height": 32],
                                         "clearcolor": "0 0 0"], "objects": [owner]]
        let manifest = root.appending(path: "scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: manifest)
        return try SceneComposition(archive: SceneArchive(manifestURL: manifest), sceneScriptEnabled: enabled,
                                    useSavedScriptValues: true)
    }

    private func pixel(_ scene: SceneComposition, time: Double = 0, x: Int, y: Int = 14,
                       level: Float = 0) throws -> [UInt8] {
        var spectrum = [Float](repeating: 0, count: 128)
        spectrum[1] = level
        spectrum[65] = level
        let frame = try scene.frame(at: time, size: CGSize(width: 64, height: 32), pointer: nil, spectrum: spectrum)
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(frame, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return Array(bytes.prefix(3))
    }

    func testGeneratedImagesHaveIndependentHandlesSpectrumAlignmentAndPaintOrder() throws {
        let drawing = try scene(source)
        XCTAssertEqual(drawing.disabledScriptCount, 0)
        XCTAssertTrue(drawing.usesSpectrum)
        XCTAssertEqual(try pixel(drawing, x: 8), [255, 0, 0])
        XCTAssertEqual(try pixel(drawing, x: 24), [0, 255, 0])
        XCTAssertEqual(try pixel(drawing, x: 40), [0, 0, 255])
        XCTAssertEqual(try pixel(drawing, x: 24, y: 10), [0, 0, 0])
        XCTAssertEqual(try pixel(drawing, x: 24, y: 24), [0, 0, 0])
        XCTAssertEqual(try pixel(drawing, time: 1, x: 24, y: 24, level: 1), [0, 255, 0])
        XCTAssertEqual(try pixel(drawing, time: 1, x: 40, y: 24, level: 1), [0, 0, 0])
        XCTAssertEqual(try pixel(drawing, time: 2, x: 32), [0, 255, 0])
        XCTAssertEqual(try pixel(drawing, x: 40), [0, 0, 255])
        try drawing.update(properties: ["gap": "20"])
        XCTAssertEqual(try pixel(drawing, time: 1, x: 48), [0, 0, 255])
    }

    func testGenerationRequiresOptInAndFixedValidatedGraph() throws {
        let disabled = try scene(source, enabled: false)
        XCTAssertEqual(disabled.disabledScriptCount, 1)
        XCTAssertFalse(disabled.usesSpectrum)
        XCTAssertEqual(try pixel(disabled, x: 24), [0, 0, 0])
        for (from, to) in [("j < 3", "j < 65"), ("j < 3", "j < scriptProperties.spacing"),
                           ("'models/stripe.json'", "thisLayer.name"),
                           ("models/stripe.json", "models/../unsafe.json"),
                           ("sortLayer(copy, position)", "sortLayer(copy, j)"),
                           ("copy.alignment", "copy.undeclared"),
                           ("copy", "thisScene"),
                           ("images.push(copy)", "thisScene.sortLayer(copy, position)"),
                           ("images.push(copy)", "if (j == 1) images.push(copy)")] {
            let invalid = source.replacingOccurrences(of: from, with: to)
            XCTAssertThrowsError(try SceneScriptProgram(invalid))
            let fallback = try scene(invalid)
            XCTAssertEqual(fallback.disabledScriptCount, 1)
            XCTAssertEqual(try pixel(fallback, x: 24), [0, 0, 0])
        }
    }

    func testOnlyReadOnlyAnglesFoldWithinExpressionBudget() throws {
        let term = "Math.sin((heading + (!reverse ? 90 : -90)) / 180 * Math.PI)"
        let sum = Array(repeating: term, count: 6).joined(separator: " + ")
        let script = "var heading = 0; var reverse = false;\n" + source.replacingOccurrences(
            of: "1 + sound.average[k], 1", with: sum + ", heading")
        let drawing = try scene(script)
        XCTAssertEqual(drawing.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(drawing, x: 24, y: 26), [0, 255, 0])
        for before in ["heading += 10;", "let heading = 15;", "reverse = true;", "let Math = 0;"] {
            let shadow = script.replacingOccurrences(of: "function update() {", with: "function update() { " + before)
            XCTAssertThrowsError(try SceneScriptProgram(shadow))
            XCTAssertThrowsError(try scene(shadow)) { error in
                guard case SceneDrawingError.budget("SceneScript expression") = error else {
                    return XCTFail("Unexpected rejection \(error)")
                }
            }
        }
    }

    private func withDiagnostic(_ body: String) -> String {
        let guarded = """
            export function update() {
                try {
                    \(body)
                    thisLayer.color = new Vec3(0,0,1);
                } catch (problem) {
                    console.error('Layer lookup', problem);
                }
            """
        return "const limit = 3;\n" + source
            .replacingOccurrences(of: "j < 3", with: "j < limit")
            .replacingOccurrences(of: "export function update() {", with: guarded)
    }

    func testDiagnosticCatchesMissingNamedLayerAndContinuesLayout() throws {
        let script = withDiagnostic("""
            if (thisLayer.alignment !== 'bottom') thisLayer.alignment = 'bottom';
            const missing = thisScene.getLayer('absent').origin;
            """)
        let drawing = try scene(script)
        XCTAssertEqual(drawing.disabledScriptCount, 0)
        XCTAssertEqual(try pixel(drawing, x: 8, y: 18), [255, 0, 0])
        XCTAssertEqual(try pixel(drawing, x: 24, y: 24, level: 1), [0, 255, 0])
        XCTAssertThrowsError(try SceneScriptProgram(script.replacingOccurrences(of: "const limit", with: "let limit")))
        XCTAssertThrowsError(try SceneScriptProgram(script.replacingOccurrences(
            of: "function init() {", with: "function init() { let limit = 2;")))
        XCTAssertThrowsError(try SceneScriptProgram(script.replacingOccurrences(
            of: "console.error('Layer lookup', problem);", with: "thisLayer.visible = false;")))
    }

    func testDiagnosticCannotSuppressBudgetMalformedInputOrEvaluationErrors() throws {
        for (body, expected) in [
            ("let n = 1 / 0;", SceneDrawingError.invalid("SceneScript value")),
            ("let n = thisLayer.noSuchProperty;", .unsupported("SceneScript layer property")),
            ("let n = thisScene.getLayer(true).origin;", .invalid("SceneScript value")),
            ("let n = thisScene.getLayer('absent').noSuchProperty;", .unsupported("SceneScript member")),
            ("for (let i=0; i<140; i++) {}", .budget("SceneScript loop iterations"))
        ] {
            let drawing = try scene(withDiagnostic(body))
            XCTAssertEqual(drawing.disabledScriptCount, 0)
            XCTAssertThrowsError(try pixel(drawing, x: 8)) {
                XCTAssertEqual($0.localizedDescription, expected.localizedDescription, body)
            }
        }
    }
}
