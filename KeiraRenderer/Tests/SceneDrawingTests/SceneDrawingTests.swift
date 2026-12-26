// SPDX-License-Identifier: MIT

import CoreImage
import CoreText
import ImageIO
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneDrawingTests: XCTestCase {
    private var directory: URL!
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let size = CGSize(width: 100, height: 80)
    private let base: Object = ["image": "blue.png", "size": "100 80", "id": 1]

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (file, color) in [("blue.png", CIColor.blue), ("red.png", .red), ("white.png", .white)] {
            let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
            try context.writePNGRepresentation(of: image, to: directory.appendingPathComponent(file), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        }
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    @discardableResult private func write(_ name: String, _ json: Object) throws -> URL {
        let path = directory.appendingPathComponent(name)
        try JSONSerialization.data(withJSONObject: json).write(to: path)
        return path
    }

    private func composition(_ objects: [Object], general: Object = [:]) throws -> SceneComposition {
        var options = general
        options["orthogonalprojection"] = ["width": 100, "height": 80]
        let path = try write("scene.json", ["general": options, "objects": objects])
        return try SceneComposition(archive: SceneArchive(manifestURL: path))
    }

    func testPlainImageCanRetainItsArtworkAfterAnUnusedRigWasRemoved() throws {
        try write("bird.json", ["puppet": "bird.mdl", "material": "red.png", "autosize": true])
        var layer: Object = ["image": "bird.json", "size": "100 80"]
        let scene = try composition([layer])
        XCTAssertEqual(try pixel(scene.frame(at: 0, size: size, pointer: nil), 50, 40).first, 255)
        layer["animationlayers"] = [["animation": 1]]
        XCTAssertThrowsError(try composition([layer]))
        layer["animationlayers"] = nil
        try Data([0]).write(to: directory.appendingPathComponent("bird.mdl"))
        XCTAssertThrowsError(try composition([layer]))
        try write("bird.json", ["puppet": "../missing.mdl", "material": "red.png"])
        XCTAssertThrowsError(try composition([layer]))
    }

    private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> [UInt8] {
        var sample = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &sample, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return sample
    }

    func testFractionalUnitPlacementInterpolatesLineWithoutExpandingQuad() throws {
        let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        let line = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 2, width: 8, height: 1))
        let source = line.composited(over: CIImage(color: .black).cropped(to: bounds))
            .insertingIntermediate(cache: false)
        let shifted = source.placed(by: .init(translationX: 0.25, y: 0.75), croppedTo: bounds.insetBy(dx: -1, dy: -1))
        XCTAssertEqual(shifted.extent, bounds.offsetBy(dx: 0, dy: 1))
        XCTAssertEqual(Int(pixel(shifted, 4, 2)[0]), 64, accuracy: 2)
        XCTAssertEqual(Int(pixel(shifted, 4, 3)[0]), 191, accuracy: 2)
    }

    func testModelMaterialLayerOrderTintAndAtomicUpdates() throws {
        try write("model.json", ["material": "material.json"])
        try write("material.json", ["passes": [["textures": ["white.png"], "shader": "genericimage2",
                                                "combos": ["VERSION": 2], "blending": "translucent"]]])
        let layer: Object = [
            "image": "model.json", "size": "20 20", "origin": "12 15 0", "alignment": "bottomleft",
            "color": ["user": "tint", "value": "1 0 0"], "alpha": ["user": "opacity", "value": 1],
            "visible": ["user": ["name": "choice", "condition": "2"], "value": true]
        ]
        let scene = try composition([base, layer])
        let frame = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(frame.extent, CGRect(origin: .zero, size: size))
        XCTAssertEqual(pixel(frame, 20, 20), [255, 0, 0, 255])
        XCTAssertEqual(pixel(frame, 20, 65), [0, 0, 255, 255])
        try scene.update(properties: ["tint": "0 1 0", "opacity": "0.5", "choice": "2"])
        let mixed = pixel(try scene.frame(at: 0, size: size, pointer: nil), 20, 20)
        XCTAssertEqual(mixed[0], 0)
        XCTAssertEqual(Int(mixed[1]), 128, accuracy: 2)
        XCTAssertEqual(Int(mixed[2]), 128, accuracy: 2)
        XCTAssertThrowsError(try scene.update(properties: ["opacity": "nan"]))
        XCTAssertEqual(pixel(try scene.frame(at: 1, size: size, pointer: nil), 20, 20), mixed)
        try scene.update(properties: ["choice": "1"])
        XCTAssertEqual(pixel(try scene.frame(at: 1, size: size, pointer: nil), 20, 20), [0, 0, 255, 255])
    }

    func testUnversionedMaterialAndNormalTintRespectColorOrder() throws {
        try write("legacy.json", ["passes": [["shader": "genericimage2", "textures": ["white.png"]]]])
        let pass: Object = ["combos": ["BLENDMODE": 0],
                            "constantshadervalues": ["color": ["user": "color", "value": "1 1 1"]]]
        let effect: Object = ["file": "effects/tint/effect.json", "passes": [pass]]
        let scene = try composition([base,
            ["image": "legacy.json", "origin": "25 40 0", "size": "20 20", "color": "1 0 0"],
            ["image": "white.png", "origin": "75 40 0", "size": "20 20", "color": "1 0 0", "effects": [effect]]])
        try scene.update(properties: ["color": "0.2 0.8 0.4"])
        let frame = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(pixel(frame, 25, 40), [255, 255, 255, 255])
        XCTAssertEqual(pixel(frame, 75, 40), [51, 204, 102, 255])
    }

    func testChildBeforeDeepParentChainAccumulatesEachTransformOnce() throws {
        let child: Object = ["image": "red.png", "parent": 1, "size": "4 4", "origin": "1 0 0"]
        let groups: [Object] = (1..<32).map { ["id": $0, "empty": true, "parent": $0 + 1, "origin": "1 0 0"] }
        let root: Object = ["id": 32, "empty": true, "origin": "20 30 0"]
        let background: Object = ["image": "blue.png", "size": "100 80"]
        let scene = try composition([background, child] + groups + [root])
        let image = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(pixel(image, 52, 30), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, 20, 30), [0, 0, 255, 255])
    }

    func testParentTransformAndMirroredTimelineAreSeekable() throws {
        let animation: Object = ["mode": "mirror", "frames": 30, "fps": 30, "keyframes": [
            ["frame": 0, "value": "0 0 0", "interpolation": "linear"], ["frame": 30, "value": "40 0 0"]
        ]]
        let group: Object = ["empty": true, "id": 11, "origin": "50 20 0", "angles": "0 0 90"]
        let child: Object = ["image": "red.png", "parent": 11, "size": "8 8",
                             "origin": ["value": "0 0 0", "animation": animation]]
        let scene = try composition([base, child, group])
        XCTAssertFalse(scene.isStatic)
        for (time, y) in [(0.25, 30), (1.0, 60), (1.75, 30), (2.0, 20), (0.25, 30)] {
            let image = try scene.frame(at: time, size: size, pointer: nil)
            XCTAssertEqual(pixel(image, 50, y), [255, 0, 0, 255])
            XCTAssertEqual(pixel(image, 50, y + 10), [0, 0, 255, 255])
        }
    }

    func testParallaxFlipsPointerYAndAspectFillCropsAtCenter() throws {
        let background: Object = ["image": "blue.png", "size": "100 80", "parallaxDepth": "0 0"]
        let layer: Object = ["image": "red.png", "size": "6 6", "parallaxdepth": "2 2"]
        let scene = try composition([background, layer], general: ["cameraparallax": true])
        let frame = try scene.frame(at: 0, size: CGSize(width: 80, height: 80), pointer: .zero)
        XCTAssertEqual(pixel(frame, 50, 32), [255, 0, 0, 255])
        XCTAssertEqual(pixel(frame, 40, 40), [0, 0, 255, 255])
    }

    func testOrthographicZoomAnimatesAroundTheCameraCenter() throws {
        let marker: Object = ["image": "red.png", "size": "6 6", "origin": "60 45 0"]
        let curve: Object = ["options": ["fps": 30, "length": 30, "mode": "single"],
                             "c0": [["frame": 0, "value": 2], ["frame": 30, "value": 1]]]
        let scene = try composition([base, marker], general: ["zoom": ["value": 1, "animation": curve]])
        XCTAssertFalse(scene.isStatic)
        let near = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(pixel(near, 70, 50), [255, 0, 0, 255])
        XCTAssertEqual(pixel(near, 60, 45), [0, 0, 255, 255])
        let far = try scene.frame(at: 2, size: size, pointer: nil)
        XCTAssertEqual(pixel(far, 70, 50), [0, 0, 255, 255])
        XCTAssertEqual(pixel(far, 60, 45), [255, 0, 0, 255])
    }

    func testOrthographicZoomUsesBoundSettingUnderStretch() throws {
        let marker: Object = ["image": "red.png", "size": "6 6", "origin": "60 45 0"]
        let scene = try composition([base, marker], general: ["zoom": ["user": "magnification", "value": 1]])
        try scene.update(properties: ["magnification": "2"])
        XCTAssertTrue(scene.isStatic)
        let wide = try scene.frame(at: 0, size: CGSize(width: 200, height: 80), pointer: nil, stretch: true)
        XCTAssertEqual(pixel(wide, 140, 50), [255, 0, 0, 255])
        XCTAssertEqual(pixel(wide, 120, 45), [0, 0, 255, 255])
    }

    func testAuthoredParallaxSeparatesOriginFromMouseAndMovesChildrenOnce() throws {
        let background: Object = ["image": "blue.png", "size": "100 80", "parallaxDepth": "0 0"]
        let parent: Object = ["id": 12, "image": "red.png", "size": "4 4", "origin": "70 30 0"]
        let child: Object = ["parent": 12, "image": "white.png", "size": "4 4", "origin": "-10 0 0"]
        var general: Object = ["cameraparallax": true, "cameraparallaxamount": 0.5, "cameraparallaxmouseinfluence": 0]
        let fixed = try composition([background, parent, child], general: general)
        let a = try fixed.frame(at: 0, size: size, pointer: .zero)
        XCTAssertEqual(pixel(a, 80, 25), [255, 0, 0, 255])
        XCTAssertEqual(pixel(a, 70, 25), [255, 255, 255, 255])
        XCTAssertEqual(pixel(a, 60, 30), [0, 0, 255, 255])
        general["cameraparallaxmouseinfluence"] = 0.4
        let moving = try composition([background, parent, child], general: general)
        let b = try moving.frame(at: 0, size: size, pointer: CGPoint(x: 1, y: 1))
        XCTAssertEqual(pixel(b, 70, 33), [255, 0, 0, 255])
        XCTAssertEqual(pixel(b, 60, 33), [255, 255, 255, 255])
        XCTAssertEqual(pixel(b, 99, 1), [0, 0, 255, 255])
    }

    func testGenericImageLightUsesAuthoredColorAndIndependentFalloff() throws {
        try requireMetal()
        try write("model.json", ["material": "material.json"])
        try write("material.json", ["passes": [["textures": ["white.png"], "shader": "genericimage4",
                                                "combos": ["LIGHTING": 1]]]])
        let plate: Object = ["image": "model.json", "size": "100 80", "parallaxDepth": "1 1"]
        let general: Object = ["ambientcolor": "0.3 0.3 0.3", "cameraparallax": true, "cameraparallaxamount": 0.2]
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = CIContext()
        func sample(_ exponent: Int, shifted: Bool = false) throws -> [UInt8] {
            let light: Object = ["light": "lpoint", "origin": "50 40 100", "color": "1 0.5 0",
                                 "intensity": 2, "radius": 200, "exponent": exponent, "parallaxDepth": "0 0"]
            let scene = try composition([plate, light], general: general)
            let frame = try scene.frame(at: 0, size: size, pointer: shifted ? .zero : nil)
            var sample = [UInt8](repeating: 0, count: 4)
            let rect = CGRect(x: shifted ? 60 : 50, y: shifted ? 32 : 40, width: 1, height: 1)
            context.render(frame, toBitmap: &sample, rowBytes: 4, bounds: rect, format: .RGBA8, colorSpace: srgb)
            return sample
        }
        let value = try sample(2)
        XCTAssertEqual(Int(value[2]), 77, accuracy: 1)
        XCTAssertEqual(Int(value[0]), 118, accuracy: 2)
        XCTAssertEqual(Int(value[1]), 97, accuracy: 2)
        XCTAssertEqual(try sample(2, shifted: true), value)
        XCTAssertGreaterThan(try sample(1)[0], value[0] + 35)
    }

    func testUpscalingOpaqueArtworkPreservesCornerPixels() throws {
        let scene = try composition([base])
        XCTAssertEqual(scene.canvasSize, size)
        let frame = try scene.frame(at: 0, size: size, pointer: nil)
        for (x, y) in [(0, 0), (0, 79), (99, 0), (99, 79)] {
            XCTAssertEqual(pixel(frame, x, y), [0, 0, 255, 255])
        }
    }

    func testTextLinksPreserveAuthoredFallbackForSlidersAndCheckboxes() throws {
        let path = try write("project.json", ["type": "scene", "general": ["properties": [
            "size": ["type": "slider", "value": 2.5], "enabled": ["type": "bool", "value": true],
            "label": ["type": "textinput", "value": "Hi"], "choice": ["type": "combo", "value": "2"]
        ]]])
        try write("scene.json", ["objects": [base]])
        let archive = try SceneArchive(manifestURL: path)
        let bindings = try Bindings(archive.propertyDefaults, scalarControls: archive.scalarControls)
        func read(_ key: String) throws -> String {
            try bindings.textTrack(["user": key, "value": "Base"]).value
        }
        XCTAssertEqual(try read("size"), "Base")
        XCTAssertEqual(try read("enabled"), "Base")
        XCTAssertEqual(try read("label"), "Hi")
        XCTAssertEqual(try read("choice"), "2")
        XCTAssertEqual(try bindings.scalar(["pointsize": ["user": "size", "value": 1]], "pointsize"), 2.5)
    }

    func testManifestDefaultsSurviveLiveEditsAndReset() throws {
        let path = try write("project.json", ["type": "scene", "general": ["properties": [
            "enabled": ["value": false], "tint": ["value": "0 1 0"], "choice": ["value": 2.0],
            "heading": ["type": "text"], "amount": ["value": 0.25]
        ]]])
        let accent: Object = ["image": "white.png", "size": "100 80",
                              "visible": ["user": "enabled", "value": true],
                              "color": ["user": "tint", "value": "1 0 0"]]
        try write("scene.json", ["objects": [base, accent]])
        let archive = try SceneArchive(manifestURL: path)
        XCTAssertEqual(archive.propertyDefaults, ["enabled": "false", "choice": "2",
                                                  "tint": "0 1 0", "amount": "0.25"])
        let scene = try SceneComposition(archive: archive)
        func center() throws -> [UInt8] {
            pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40)
        }
        XCTAssertEqual(try center(), [0, 0, 255, 255])
        try scene.update(properties: ["enabled": "true"])
        XCTAssertEqual(try center(), [0, 255, 0, 255])
        try scene.update(properties: ["enabled": "true", "tint": "1 0 0"])
        XCTAssertEqual(try center(), [255, 0, 0, 255])
        try scene.update(properties: [:])
        XCTAssertEqual(try center(), [0, 0, 255, 255])
    }

    func testStretchChangesStaticProjectionWithoutChangingLayerClipping() throws {
        let layer: Object = ["image": "red.png", "size": "20 20", "origin": "50 40 0"]
        let scene = try composition([base, layer])
        let wide = CGSize(width: 200, height: 80)
        for stretch in [false, true, false] {
            let frame = try scene.frame(at: 0, size: wide, pointer: nil, stretch: stretch)
            XCTAssertEqual(pixel(frame, 100, 55), stretch ? [0, 0, 255, 255] : [255, 0, 0, 255])
            XCTAssertEqual(pixel(frame, 79, 40), [0, 0, 255, 255])
            XCTAssertEqual(pixel(frame, 80, 40), [255, 0, 0, 255])
        }
    }

    func testRepeatingTextureBlendsCornersAndHonorsEdgeFlags() throws {
        for flags: UInt32 in [0, 2, 8] {
            var bytes = Data("TEXV0005\0TEXI0001\0".utf8)
            func words(_ values: UInt32...) {
                for number in values { withUnsafeBytes(of: number.littleEndian) { bytes.append(contentsOf: $0) } }
            }
            words(0, flags, 2, 2, 2, 2, 0)
            bytes += Data("TEXB0003\0".utf8)
            words(1, .max, 1, 2, 2, 0, 0, 16)
            bytes.append(contentsOf: [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255])
            try bytes.write(to: directory.appendingPathComponent("quad.tex"))
            let scene = try composition([["image": "quad.tex", "size": "100 80"]])
            let frame = try scene.frame(at: 0, size: size, pointer: nil)
            let corner = pixel(frame, 0, 79)
            if flags == 0 {
                XCTAssertTrue(corner.prefix(3).allSatisfy { (120...135).contains($0) }, "\(corner)")
            } else {
                XCTAssertEqual(corner, [255, 0, 0, 255])
            }
        }
    }

    func testStaticSceneReusesTheGraphUntilResizeOrPropertyEdit() throws {
        let layer: Object = ["image": "white.png", "size": "100 80", "color": ["user": "tint", "value": "1 0 0"]]
        let scene = try composition([layer])
        XCTAssertTrue(scene.isStatic)
        let first = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertTrue(try scene.frame(at: 1, size: size, pointer: .zero) === first)
        let resized = try scene.frame(at: 2, size: CGSize(width: 50, height: 40), pointer: nil)
        XCTAssertEqual(resized.extent.width, 50)
        XCTAssertEqual(pixel(resized, 20, 20), [255, 0, 0, 255])
        try scene.update(properties: ["tint": "0 1 0"])
        let updated = try scene.frame(at: 3, size: resized.extent.size, pointer: nil)
        XCTAssertEqual(pixel(updated, 20, 20), [0, 255, 0, 255])
    }

    func testEffectPagesKeepOrderAndChargeVisibleLayersOnly() throws {
        try requireMetal()
        let filter: Object = ["file": "effects/tint/effect.json",
                              "passes": [["constantshadervalues": ["color": "1 0 0"]]]]
        let tinted: Object = ["image": "white.png", "size": "100 80", "effects": [filter]]
        let hidden: Object = ["image": "white.png", "effects": [filter], "parent": 41]
        let group: Object = ["empty": true, "id": 41, "visible": false]
        let layers = Array(repeating: tinted, count: 33) + [group] + Array(repeating: hidden, count: 33)
        let scene = try composition(layers + [["image": "blue.png", "size": "12 12"]])
        let frame = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(pixel(frame, 20, 20), [255, 0, 0, 255])
        XCTAssertEqual(pixel(frame, 50, 40), [0, 0, 255, 255])
        XCTAssertThrowsError(try composition(Array(repeating: tinted, count: 65)))
        XCTAssertThrowsError(try composition([["image": "white.png", "effects": Array(repeating: filter, count: 33)]]))
    }

    func testMaterialScriptFallbackIsCountedOnceAndNeverRunsCode() throws {
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("materials"),
                                                withIntermediateDirectories: false)
        try write("model.json", ["material": "materials/m.json"])
        let alpha: Object = ["value": 1, "script": "not valid script"]
        try write("materials/m.json", ["passes": [["textures": ["white.png"], "shader": "genericimage2",
                    "constantshadervalues": ["alpha": alpha], "blending": "translucent"]]])
        let path = try write("scene.json", ["objects": [["image": "model.json"], ["image": "model.json"]]])
        let archive = try SceneArchive(manifestURL: path)
        XCTAssertThrowsError(try SceneComposition(archive: archive))
        XCTAssertThrowsError(try SceneComposition(archive: archive, sceneScriptEnabled: true))
        let scene = try SceneComposition(archive: archive, useSavedScriptValues: true)
        XCTAssertEqual(scene.disabledScriptCount, 1)
        try scene.update(properties: [:])
        XCTAssertEqual(scene.disabledScriptCount, 1)
        let live = try SceneComposition(archive: archive, sceneScriptEnabled: true, useSavedScriptValues: true)
        XCTAssertEqual(live.disabledScriptCount, 1)
        _ = try live.frame(at: 0, size: size, pointer: nil)
    }

    func testInactiveEffectAndBloomBindingsReevaluateOnOptionChanges() throws {
        let zero: Object = ["script": "export function update() { return 0; }", "value": 1]
        let fade: Object = ["script": "export function update() { shared.tint = new Vec3(1, 0, 0); return 0; }", "value": 1]
        let filter: Object = ["file": "effects/opacity/effect.json", "visible": ["value": false, "user": "fade"],
                              "passes": [["constantshadervalues": ["alpha": fade]]]]
        let layer: Object = ["image": "red.png", "size": "100 80", "effects": [filter]]
        let general: Object = ["bloomhdr": false, "bloomstrength": zero, "bloomhdrstrength": zero]
        let indicator: Object = ["image": "white.png", "size": "8 8", "origin": "8 8 0",
                                 "color": ["value": "0 1 0", "script": "export function update() { return shared.tint; }"]]
        let url = try write("scene.json", ["objects": [base, layer, indicator], "general": general])
        let archive = try SceneArchive(manifestURL: url)
        let scene = try SceneComposition(archive: archive, sceneScriptEnabled: true)
        XCTAssertEqual(scene.disabledScriptCount, 0)
        let first = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(pixel(first, 50, 40), [255, 0, 0, 255])
        XCTAssertEqual(pixel(first, 8, 8), [255, 0, 0, 255])
        try scene.update(properties: ["fade": "true"])
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(pixel(try scene.frame(at: 1, size: size, pointer: nil), 50, 40), [0, 0, 255, 255])
        try scene.update(properties: ["fade": "false"])
        XCTAssertEqual(scene.disabledScriptCount, 0)
        XCTAssertEqual(pixel(try scene.frame(at: 2, size: size, pointer: nil), 50, 40), [255, 0, 0, 255])
    }

    func testStockRefractionRecognizesOnlyTheCanvasInItsFirstPass() throws {
        func scene(_ path: String, _ source: String) throws -> SceneComposition {
            let input: Object = ["textures": [NSNull(), source] as [Any]]
            let warp: Object = ["textures": [NSNull(), "white.png", "red.png"] as [Any],
                                "constantshadervalues": ["ripplestrength": 0.12, "scale": "1 1"] as Object]
            var layer = base
            layer["effects"] = [["file": "effects/\(path)/effect.json", "passes": [input, warp]] as Object]
            return try composition([layer])
        }
        let stock = try scene("refract", "_rt_FullFrameBuffer")
        XCTAssertNoThrow(try stock.frame(at: 0, size: size, pointer: nil))
        XCTAssertThrowsError(try scene("refract", "_rt_unrelated"))
        XCTAssertThrowsError(try scene("refraction", "red.png"))
    }

    func testShimmerHonorsDelayMapMaskGradientAndStyle() throws {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let background = CIImage(color: .blue).cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: background, to: directory.appendingPathComponent("full-size.png"),
                                           format: .RGBA8, colorSpace: colorSpace)
        let stripe = CIImage(color: .white).cropped(to: CGRect(x: 62, y: 0, width: 8, height: 4))
        let field = stripe.composited(over: CIImage(color: .black)
            .cropped(to: CGRect(x: 0, y: 0, width: 100, height: 4)))
        try context.writePNGRepresentation(of: field, to: directory.appendingPathComponent("stripe.png"),
                                           format: .RGBA8, colorSpace: colorSpace)
        func sample(_ time: Double, x: Int = 50, y: Int = 40, mask: String = "white.png",
                    offset: Any = NSNull(), gradient: Any = "stripe.png", style: Int = 0) throws -> [UInt8] {
            let controls: Object = ["amount": 1, "speed": 0.5, "delay": 2, "granularity": 1,
                                    "direction": Double.pi / 2, "timescale": 0.25, "width": 0.5]
            let pass: Object = ["constantshadervalues": controls, "combos": ["MODE": style, "BLENDMODE": 9],
                                "textures": [NSNull(), mask, offset, gradient]]
            var layer = base
            layer["image"] = "full-size.png"
            layer["effects"] = [["file": "effects/shimmer/effect.json", "passes": [pass]] as Object]
            let scene = try composition([layer])
            return pixel(try scene.frame(at: time, size: size, pointer: nil), x, y)
        }
        // At a quarter turn, a stripe travels left by half a layer width per second.
        XCTAssertGreaterThan(try sample(0.31)[0], 230)
        XCTAssertGreaterThan(try sample(0.31, y: 15)[0], 230)
        XCTAssertEqual(try sample(0.81)[0], 0)
        XCTAssertGreaterThan(try sample(0.81, x: 25)[0], 230)
        XCTAssertEqual(try sample(0.31, mask: "blue.png")[0], 0)
        XCTAssertEqual(try sample(0.06)[0], 0)
        XCTAssertGreaterThan(try sample(0.06, offset: "white.png")[0], 230)
        XCTAssertGreaterThan(try sample(0.63, style: 1)[0], 230)
        XCTAssertEqual(try sample(0.25, gradient: "red.png"), [255, 0, 255, 255])
        XCTAssertEqual(try sample(2.31), [0, 0, 255, 255])
        XCTAssertGreaterThan(try sample(4.31)[0], 230)
        XCTAssertGreaterThan(try sample(0.31, gradient: NSNull())[0], 230)
    }

    func testEditorShakeMovesArtworkWithoutInstalledUtilityTextures() throws {
        let stripe = CIImage(color: .red).cropped(to: CGRect(x: 25, y: 0, width: 50, height: 80))
        let artwork = stripe.composited(over: CIImage(color: .blue)).cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: artwork, to: directory.appendingPathComponent("stripe.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        var layer = base
        layer["image"] = "stripe.png"
        let pass: Object = ["textures": [NSNull(), "util/white"] as [Any],
                            "constantshadervalues": ["speed": 1, "strength": 0.3, "friction": "1 1"] as Object]
        layer["effects"] = [["file": "effects/shake/effect.json", "passes": [pass]] as Object]
        let scene = try composition([layer])
        func scan(_ time: Double) throws -> [UInt8] {
            let frame = try scene.frame(at: time, size: size, pointer: nil)
            var line = [UInt8](repeating: 0, count: 400)
            context.render(frame, toBitmap: &line, rowBytes: 400, bounds: CGRect(x: 0, y: 30, width: 100, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return line
        }
        XCTAssertNotEqual(try scan(0), try scan(.pi / 2))
    }

    func testAudioShakeReplacesClockAndAppliesDirectionalOffsetOnce() throws {
        try requireMetal()
        let resources = SceneResources(try SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        let stripe = CIImage(color: .red).cropped(to: CGRect(x: 25, y: 0, width: 50, height: 80))
        let art = stripe.composited(over: CIImage(color: .blue)).cropped(to: CGRect(origin: .zero, size: size))
        func red(_ x: Int, time: Double, left: Float, right: Float, direction: Int = 0) throws -> UInt8 {
            let controls: Object = ["strength": 0.3, "speed": 1, "audiobounds": "0 1",
                                    "frequencymin": 1, "frequencymax": 1, "audioamount": 1]
            let pass: Object = ["textures": [NSNull(), "util/white"] as [Any],
                                "constantshadervalues": controls, "combos": ["AUDIOPROCESSING": 1, "DIRECTION": direction]]
            var levels = [Float](repeating: 0, count: 128)
            levels[4] = left
            levels[68] = right
            let effect = try SurfaceEffect(kind: .shake, passes: [pass], bindings: Bindings([:]), resources: resources)
            let output = try effect.apply(to: art, time: time, spectrum: levels, pointer: .zero, previousLayers: [:])
            return pixel(output, x, 40)[0]
        }
        XCTAssertEqual(try red(21, time: .pi / 2, left: 0, right: 1), 0)
        XCTAssertEqual(try red(21, time: 0, left: 0.5, right: 0), 255)
        XCTAssertEqual(try red(18, time: 0, left: 0.5, right: 0), 0)
        XCTAssertEqual(try red(21, time: 0, left: 1, right: 0, direction: 1), 0)
        XCTAssertEqual(try red(78, time: 0, left: 1, right: 0, direction: 2), 255)
    }

    func testAnimatedShakeTracksAndExtendedHandlesAreSeekable() throws {
        let curve: Object = ["options": ["fps": 2, "length": 2, "mode": "mirror"],
            "c0": [["frame": 0, "value": 0, "front": ["x": 1.25, "y": 0]],
                   ["frame": 2, "value": 16, "back": ["x": -1.25, "y": 0]]]]
        let general: Object = ["camerashake": true, "camerashakeamplitude": ["value": 0, "animation": curve],
                               "camerashakespeed": 0]
        let layer: Object = ["image": "red.png", "size": "8 8"]
        let scene = try composition([base, layer], general: general)
        XCTAssertFalse(scene.isStatic)
        // A zero-speed camera holds on the positive X axis. The amplitude
        // is a percentage of the smaller canvas dimension (80 pixels).
        for (time, x) in [(0.0, 50), (1.0, 37), (0.5, 44), (0.0, 50)] {
            let frame = try scene.frame(at: time, size: size, pointer: nil)
            XCTAssertEqual(pixel(frame, x, 40), [255, 0, 0, 255])
        }
    }

    func testStaticClassificationTracksEffectAndCameraUpdates() throws {
        let spin: Object = ["file": "effects/spin/effect.json",
                            "passes": [["constantshadervalues": ["speed": ["user": "speed", "value": 0]]]]]
        let blur: Object = ["file": "effects/blur/effect.json"]
        let layer: Object = ["image": "white.png", "effects": [blur, spin]]
        let general: Object = ["cameraparallax": ["user": "mouse", "value": false]]
        let scene = try composition([layer], general: general)
        XCTAssertTrue(scene.isStatic)
        try scene.update(properties: ["speed": "1"])
        XCTAssertFalse(scene.isStatic)
        try scene.update(properties: ["mouse": "true"])
        XCTAssertFalse(scene.isStatic)
        try scene.update(properties: [:])
        XCTAssertTrue(scene.isStatic)
    }

    func testRejectsScriptsUnknownShadersAndInvalidHierarchy() throws {
        XCTAssertThrowsError(try composition([["image": "red.png", "alpha": ["value": 1, "script": "bad"]]]))
        XCTAssertThrowsError(try composition([["image": "red.png", "id": 1, "parent": 2],
                                              ["empty": true, "id": 2, "parent": 1]]))
        XCTAssertThrowsError(try composition([base, base]))
        try write("shader.json", ["passes": [["textures": ["red.png"], "shader": "custom"]]])
        XCTAssertThrowsError(try composition([["image": "shader.json"]])) { error in
            XCTAssertTrue(error.localizedDescription.contains("shader"))
        }
        XCTAssertThrowsError(try composition([["model": "character.obj"]]))
        XCTAssertThrowsError(try composition([]))
        XCTAssertThrowsError(try composition([["image": "red.png", "animationlayers": [["name": "rig"]]]]))
        XCTAssertThrowsError(try composition([["image": "red.png", "alpha": ["expression": "ignored"]]]))
        XCTAssertThrowsError(try composition([base], general: ["fogdistance": true]))
        XCTAssertThrowsError(try composition([["image": "red.png", "alpha": [
            "animation": ["mode": "time_of_day", "frames": 3], "value": 1
        ]]]))
    }

    func testStepLoopSingleAndMalformedKeyframes() throws {
        let keys: [Object] = [["frame": 0, "value": 0, "interpolation": "step"],
                              ["frame": 10, "value": 0.25, "interpolation": "linear"],
                              ["frame": 20, "value": 1]]
        var timeline: Object = ["frames": 20, "fps": 10, "keyframes": keys]
        let loop = try Track(.zero, timeline: timeline, width: 1, relative: false)
        XCTAssertEqual(loop.at(0.99).x, 0)
        XCTAssertEqual(loop.at(1).x, 0.25)
        XCTAssertEqual(loop.at(1.5).x, 0.625)
        XCTAssertEqual(loop.at(2).x, 0)
        timeline["mode"] = "single"
        let single = try Track(.zero, timeline: timeline, width: 1, relative: false)
        XCTAssertEqual(single.at(200).x, 1)
        timeline["keyframes"] = [keys[0], keys[0]]
        XCTAssertThrowsError(try Track(.zero, timeline: timeline, width: 1, relative: false))
    }

    func testExportedParallaxResponseToPointerStep() throws {
        // The marker starts at x=320. A quarter-screen move should settle
        // at x=160. Sample at 100 ms, before the slower responses settle.
        let output = CGSize(width: 640, height: 80)
        let marker: Object = ["image": "red.png", "size": "4 4", "origin": "320 40 0",
                              "parallaxDepth": "1 1"]
        let targets: [(Double?, Int)] = [(nil, 216), (0.0, 160), (0.01, 214), (0.1, 216), (0.4, 223), (1.2, 245), (2.0, 274),
                                         (2.4, 291), (3.0, 320)]
        for (delay, x) in targets {
            var general: Object = ["orthogonalprojection": ["width": 640, "height": 80],
                                   "cameraparallax": true, "cameraparallaxamount": 1,
                                   "cameraparallaxmouseinfluence": 1]
            if let delay { general["cameraparallaxdelay"] = delay }
            let doc: Object = ["camera": ["eye": "0 0 1", "up": "0 1 0"],
                               "general": general, "objects": [marker]]
            let file = try write("scene.json", doc)
            let scene = try SceneComposition(archive: SceneArchive(manifestURL: file))
            _ = try scene.frame(at: 0, size: output, pointer: nil)
            let pointer = CGPoint(x: 0.75, y: 0.5)
            let frame = try scene.frame(at: 0.1, size: output, pointer: pointer)
            XCTAssertEqual(pixel(frame, x, 40), [255, 0, 0, 255], "delay \(String(describing: delay))")
        }
    }

    func testExportedParallaxPreservesReverseGainAndSettlesIndependentlyOfFrameRate() throws {
        let marker: Object = ["image": "red.png", "size": "4 4", "origin": "50 40 0"]
        let options: Object = ["orthogonalprojection": ["width": 100, "height": 80],
                               "cameraparallax": true, "cameraparallaxamount": 0.2,
                               "cameraparallaxdelay": 2, "cameraparallaxmouseinfluence": -3]
        let doc: Object = ["camera": ["eye": "0 0 1", "up": "0 1 0"], "general": options, "objects": [base, marker]]
        let url = try write("scene.json", doc)
        for steps in [1, 24] {
            let scene = try SceneComposition(archive: SceneArchive(manifestURL: url))
            let pointer = CGPoint(x: 0, y: 0.5)
            var frame = try scene.frame(at: 0, size: size, pointer: nil)
            for tick in 1...steps {
                // A delay of 2 has a measured half-life of 202 ms.
                let time = 0.202 * Double(tick) / Double(steps)
                frame = try scene.frame(at: time, size: size, pointer: pointer)
            }
            XCTAssertEqual(pixel(frame, 35, 40), [255, 0, 0, 255])
            XCTAssertEqual(pixel(try scene.frame(at: 3, size: size, pointer: pointer), 20, 40), [255, 0, 0, 255])
        }
    }

    func testDelayedPointerAndUserConditionWithQuotedSpaces() throws {
        let item: Object = [
            "image": "red.png", "size": "4 4", "parallaxdepth": "4 0",
            "visible": ["user": "theme", "condition": "value=='deep blue'", "value": false]
        ]
        let scene = try composition([base, item], general: ["cameraparallax": true, "cameraparallaxdelay": 1])
        try scene.update(properties: ["theme": "deep blue"])
        _ = try scene.frame(at: 0, size: size, pointer: nil)
        let delayed = try scene.frame(at: log(2.0), size: size, pointer: .zero)
        XCTAssertEqual(pixel(delayed, 60, 40), [255, 0, 0, 255])
        let steady = try scene.frame(at: 10, size: size, pointer: .zero)
        XCTAssertEqual(pixel(steady, 70, 40), [255, 0, 0, 255])
    }

    func testRejectsEmptyOutputInvalidGeometryAndResourceExhaustion() throws {
        let hidden = try composition([["image": "blue.png", "visible": false]])
        XCTAssertThrowsError(try hidden.frame(at: 0, size: size, pointer: nil))
        let scene = try composition([base])
        XCTAssertThrowsError(try scene.frame(at: .nan, size: size, pointer: nil))
        XCTAssertThrowsError(try scene.frame(at: 0, size: CGSize(width: 10_000, height: 10_000), pointer: nil))
        XCTAssertThrowsError(try scene.frame(at: 0, size: size, pointer: CGPoint(x: CGFloat.nan, y: 0)))
        XCTAssertThrowsError(try composition(Array(repeating: ["image": "red.png"], count: 129)))
    }
}

extension SceneDrawingTests {
    func testAnimatedTEXUsesTopLeftAtlasCoordinatesAndPerFrameTiming() throws {
        // A vertical page, red on top and blue below. The first frame is shorter.
        var bytes = Data("TEXV0005\0TEXI0001\0".utf8)
        func words(_ values: [UInt32]) {
            for value in values {
                withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
            }
        }
        words([0, 4, 1, 2, 1, 2, 0])
        bytes.append(contentsOf: "TEXB0003\0".utf8)
        words([1, .max, 1, 1, 2, 0, 0, 8])
        bytes.append(contentsOf: [255, 0, 0, 255, 0, 0, 255, 255])
        bytes.append(contentsOf: "TEXS0003\0".utf8)
        words([2, 1, 1])
        for (duration, y) in [(Float(0.125), Float(0)), (0.375, 1)] {
            let fields: [Float] = [duration, 0, y, 1, 0, 0, 1]
            words([0] + fields.map(\.bitPattern))
        }
        try bytes.write(to: directory.appendingPathComponent("atlas.tex"))
        let scene = try composition([["image": "atlas.tex", "size": "100 80"]])
        XCTAssertFalse(scene.isStatic)
        for (time, red) in [(0.0, true), (0.125, false), (0.49, false), (0.5, true), (0.51, true)] {
            let frame = try scene.frame(at: time, size: size, pointer: nil)
            let expected: [UInt8] = red ? [255, 0, 0, 255] : [0, 0, 255, 255]
            XCTAssertEqual(pixel(frame, 50, 40), expected)
            XCTAssertEqual(pixel(frame, 50, 79), expected)
        }
    }

    func testGrayscaleMaskOnlyAppliesTheEffectToItsWhiteHalf() throws {
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 16))
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        try context.writePNGRepresentation(of: white.composited(over: black),
                                           to: directory.appendingPathComponent("mask.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let pass: Object = ["textures": [NSNull(), "mask.png"], "constantshadervalues": ["color": "1 0 0"]]
        let tint: Object = ["file": "effects/tint/effect.json", "passes": [pass]]
        let layer: Object = ["image": "white.png", "size": "100 80", "effects": [tint]]
        let frame = try composition([layer]).frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(pixel(frame, 20, 40), [255, 0, 0, 255])
        XCTAssertEqual(pixel(frame, 80, 40), [255, 255, 255, 255])
    }

    func testGIFUsesIndividualFrameDelaysAndLoops() throws {
        let path = directory.appendingPathComponent("motion.gif")
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(path as CFURL, "com.compuserve.gif" as CFString, 2, nil))
        for (color, delay) in [(CIColor.red, 0.1), (.blue, 0.3)] {
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let frame = try XCTUnwrap(context.createCGImage(CIImage(color: color), from: bounds))
            let info = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
            CGImageDestinationAddImage(output, frame, info as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let scene = try composition([["image": "motion.gif"]])
        XCTAssertFalse(scene.isStatic)
        for (time, red) in [(0.05, true), (0.12, false), (0.35, false), (0.45, true)] {
            let frame = try scene.frame(at: time, size: size, pointer: nil)
            XCTAssertEqual(pixel(frame, 50, 40), red ? [255, 0, 0, 255] : [0, 0, 255, 255])
        }
        try Data("broken".utf8).write(to: path)
        XCTAssertThrowsError(try composition([["image": "motion.gif"]]))
    }

    func testOptionDescriptorsAreLiteralAndSiblingExpressionsStaySeparate() throws {
        let bindings = try Bindings(["mode": "1", "theme": "deep blue"])
        func matches(_ key: String, _ token: Any) throws -> Bool {
            let spec: Object = ["user": ["name": key, "condition": token], "value": false]
            let result = try bindings.resolved(spec)
            return try XCTUnwrap(result as? Bool)
        }
        XCTAssertTrue(try matches("mode", "1"))
        XCTAssertTrue(try matches("mode", 1))
        XCTAssertTrue(try matches("mode", 1.0))
        XCTAssertFalse(try matches("mode", "value == 1"))
        XCTAssertFalse(try matches("mode", "01"))
        XCTAssertTrue(try matches("theme", "deep blue"))
        XCTAssertThrowsError(try matches("mode", String(repeating: "x", count: 513)))
    }

    func testMotePaletteRequiresExactPairAndResolvesEachControl() throws {
        let scene = try write("scene.json", ["objects": [base]])
        let input = try SceneArchive(manifestURL: scene)
        let resources = SceneResources(input)
        let bindings = try Bindings(["left": "1 0 0", "right": "0 1 0"])
        var pass: Object = ["textures": ["white.png"], "shader": "particle", "blending": "additive",
                            "combos": ["USERCOLORBLEND": 1, "WORLDBLUR": 1],
                            "usershadervalues": ["left": "color1", "right": "color2"]]
        let material = try MoteProgram.material(pass, resources: resources, bindings: bindings)
        let palette = try XCTUnwrap(material.mote)
        XCTAssertEqual(palette.first.x, 1)
        XCTAssertEqual(palette.first.y, 0)
        XCTAssertEqual(palette.second.y, 1)
        XCTAssertEqual(palette.second.x, 0)
        XCTAssertTrue(palette.worldBlur)
        XCTAssertEqual(material.spriteScale, 0.5)
        // Shader name and flags alone cannot opt a project into this mode.
        try write("sprite.json", ["passes": [pass]])
        XCTAssertNil(try resources.material("sprite.json", bindings: bindings).mote)
        pass["combos"] = ["USERCOLORBLEND": 1, "WORLDBLUR": 2]
        XCTAssertThrowsError(try MoteProgram.material(pass, resources: resources, bindings: bindings))
        pass["textures"] = ["white.png", "red.png"]
        XCTAssertThrowsError(try MoteProgram.material(pass, resources: resources, bindings: bindings))
    }

    func testTranslucentParticleOverbrightSaturatesBeforeOpacity() throws {
        try write("sprite.json", ["passes": [["shader": "genericparticle", "textures": ["white.png"],
              "blending": "translucent", "constantshadervalues": ["ui_editor_properties_overbright": 5]]]])
        try write("particle.json", [
            "material": "sprite.json", "maxcount": 1, "emitter": [["name": "boxrandom", "rate": 4]],
            "initializer": [["name": "sizerandom", "min": 16] as Object,
                            ["name": "alpharandom", "min": 0.25] as Object]
        ])
        let scene = try composition([base, ["particle": "particle.json", "origin": "30 50 0"]])
        let image = try scene.frame(at: 0.25, size: size, pointer: nil)
        let value = pixel(image, 30, 50)
        XCTAssertEqual(Int(value[0]), 64, accuracy: 2)
        XCTAssertEqual(Int(value[1]), 64, accuracy: 2)
        XCTAssertEqual(value[2], 255)
    }

    func testMappedParticleTintUpdatesAndRejectsDuplicateAliases() throws {
        try write("sprite.json", ["passes": [["shader": "genericparticle", "textures": ["white.png"],
                                                "usershadervalues": ["accent": "Tint"]]]])
        try write("particle.json", [
            "material": "sprite.json", "maxcount": 1, "emitter": [["name": "boxrandom", "rate": 4]],
            "initializer": [["name": "sizerandom", "min": 16]]
        ])
        let emitter: Object = ["particle": "particle.json", "origin": "30 50 0"]
        let scene = try composition([base, emitter])
        for (value, expected) in [("1 0 0", [255, 0, 0, 255]), ("0 1 0", [0, 255, 0, 255])] {
            try scene.update(properties: ["accent": value])
            let image = try scene.frame(at: 0.25, size: size, pointer: nil)
            XCTAssertEqual(pixel(image, 30, 50), expected.map(UInt8.init))
        }
        try write("sprite.json", ["passes": [["shader": "genericparticle", "textures": ["white.png"],
                                                "usershadervalues": ["a": "Tint", "b": "tint"]]]])
        XCTAssertThrowsError(try composition([base, emitter]))
    }

    func testMaterialAndEffectCommentsPreserveLiteralSlashesAndStrictSceneJSON() throws {
        let root = directory.appendingPathComponent("materials")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let effect = directory.appendingPathComponent("effects/filmgrain")
        try FileManager.default.createDirectory(at: effect, withIntermediateDirectories: true)
        let contents = """
        {
            // "cullmode": "nocull",
            "text": "a//b"
        }
        """
        let file = try write("scene.json", ["objects": [base]])
        try contents.write(to: effect.appendingPathComponent("effect.json"), atomically: true, encoding: .utf8)
        for folder in [root, effect, directory!] {
            try contents.write(to: folder.appendingPathComponent("field.json"), atomically: true, encoding: .utf8)
        }
        let resources = try SceneResources(SceneArchive(manifestURL: file))
        let field = try resources.json("materials/field.json")
        XCTAssertEqual(field["text"] as? String, "a//b")
        XCTAssertNil(field["cullmode"])
        XCTAssertEqual(try resources.json("effects/filmgrain/effect.json")["text"] as? String, "a//b")
        XCTAssertThrowsError(try resources.json("effects/filmgrain/field.json"))
        XCTAssertThrowsError(try resources.json("field.json"))
    }

    func testLiveParticlePickerReplacesFixedInitializerAndCountCanDisableIt() throws {
        try write("sprite.json", ["passes": [["shader": "genericparticle", "textures": ["white.png"]]]])
        try write("particle.json", [
            "material": "sprite.json", "maxcount": 1,
            "emitter": [["name": "boxrandom", "rate": 4]],
            "initializer": [["name": "sizerandom", "min": 16],
                            ["name": "colorrandom", "min": "128 128 128", "max": "128 128 128"]]
        ])
        let instance: Object = ["colorn": ["user": "picker", "value": "0.5 0.5 0.5"],
                                "count": ["user": "count", "value": 1]]
        let scene = try composition([base, ["particle": "particle.json", "origin": "30 50 0",
                                            "instanceoverride": instance]])
        let gray = try scene.frame(at: 0.25, size: size, pointer: nil)
        XCTAssertEqual(pixel(gray, 30, 50), [128, 128, 128, 255])
        XCTAssertEqual(pixel(gray, 33, 50), [128, 128, 128, 255])
        XCTAssertEqual(pixel(gray, 34, 50), [0, 0, 255, 255])
        try scene.update(properties: ["picker": "0.2 0.8 0.4"])
        let green = try scene.frame(at: 0.25, size: size, pointer: nil)
        XCTAssertEqual(pixel(green, 30, 50), [10, 163, 41, 255])
        try scene.update(properties: ["count": "0"])
        let hidden = try scene.frame(at: 0.25, size: size, pointer: nil)
        XCTAssertEqual(pixel(hidden, 30, 50), [0, 0, 255, 255])
    }

    func testSpriteBirthGravityOpacityExpiryAndSeek() throws {
        let emitter: Object = [
            "material": "red.png", "maxcount": 1,
            "emitter": [["name": "boxrandom", "instantaneous": 1, "rate": 0]],
            "initializer": [
                ["name": "lifetimerandom", "min": 2], ["name": "sizerandom", "min": 6],
                ["name": "velocityrandom", "min": "20 0 0"]
            ],
            "operator": [["name": "movement", "gravity": "0 -20 0"],
                         ["name": "alphafade", "fadeintime": 0.5, "fadeouttime": 0.8]]
        ]
        try write("particle.json", emitter)
        let scene = try composition([base, ["particle": "particle.json", "origin": "30 50 0"]])
        XCTAssertFalse(scene.isStatic)
        let half = pixel(try scene.frame(at: 0.5, size: size, pointer: nil), 40, 47)
        XCTAssertEqual(Int(half[0]), 128, accuracy: 2)
        XCTAssertEqual(Int(half[2]), 128, accuracy: 2)
        let full = try scene.frame(at: 1, size: size, pointer: nil)
        XCTAssertEqual(pixel(full, 50, 40), [255, 0, 0, 255])
        XCTAssertEqual(pixel(full, 30, 50), [0, 0, 255, 255])
        XCTAssertEqual(pixel(try scene.frame(at: 2, size: size, pointer: nil), 70, 10), [0, 0, 255, 255])
        XCTAssertEqual(pixel(try scene.frame(at: 0.5, size: size, pointer: nil), 40, 47), half)
    }

    func testProjectedFlatLayerAndSavedScriptValueDoNotRequireExecution() throws {
        try requireMeshOutput()
        let layer: Object = ["image": "red.png", "size": "60 40", "angles": "0 60 0",
                             "alpha": ["script": "not an executable program", "value": 0.5]]
        XCTAssertThrowsError(try composition([base, layer]))
        let manifest = directory.appendingPathComponent("scene.json")
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: manifest), useSavedScriptValues: true)
        XCTAssertEqual(scene.disabledScriptCount, 1)
        let frame = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(Int(pixel(frame, 60, 40)[0]), 128, accuracy: 2)
        XCTAssertEqual(pixel(frame, 70, 40), [0, 0, 255, 255])
    }

    func testOverlappingSpritesCanFitPresentationWithoutRelaxingExactFrameBudget() throws {
        try requireMetal()
        try write("fog.json", [
            "material": "red.png", "maxcount": 70,
            "emitter": [["name": "boxrandom", "instantaneous": 70, "rate": 0]],
            "initializer": [["name": "lifetimerandom", "min": 4], ["name": "sizerandom", "min": 300]]
        ])
        let particle: Object = ["particle": "fog.json", "origin": "50 40 0"]
        let path = try write("scene.json", ["general": ["orthogonalprojection": ["width": 100, "height": 80]],
                                             "objects": [base, particle]])
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: path), instancedParticles: true)
        let hd = CGSize(width: 1920, height: 1080)
        XCTAssertThrowsError(try scene.frame(at: 0, size: hd, pointer: nil)) { error in
            guard case SceneDrawingError.budget("particle fill") = error else { return XCTFail("\(error)") }
        }
        let image = try scene.frame(at: 0, size: hd, pointer: nil, fitWorkingSet: true)
        XCTAssertEqual(image.extent.size, CGSize(width: 1536, height: 864))
        XCTAssertEqual(pixel(image, 768, 432), [255, 0, 0, 255])
        XCTAssertThrowsError(try scene.frame(at: 1, size: hd, pointer: nil))
    }

    func testDenseParticlesUseInstancedDrawAndRemainSeekable() throws {
        try requireMetal()
        try write("particle.json", [
            "material": "red.png", "maxcount": 300, "operator": [["name": "movement"]],
            "emitter": [["name": "boxrandom", "instantaneous": 300, "rate": 0]],
            "initializer": [["name": "lifetimerandom", "min": 2], ["name": "sizerandom", "min": 8],
                            ["name": "velocityrandom", "min": "20 0 0"]]
        ])
        let particle: Object = ["particle": "particle.json", "origin": "30 50 0"]
        XCTAssertThrowsError(try composition([base, particle]))
        let manifest = directory.appendingPathComponent("scene.json")
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: manifest), instancedParticles: true)
        for t in [0.5, 1.0, 0.5] {
            let frame = try scene.frame(at: t, size: size, pointer: nil)
            XCTAssertEqual(pixel(frame, 30 + Int(t * 20), 50), [255, 0, 0, 255])
            XCTAssertEqual(pixel(frame, 30, 50), [0, 0, 255, 255])
        }
    }

    func testSpinUsesRadiansForSpeedAndAngleOnlyOrientsTheEllipse() throws {
        try requireMetal()
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        let bounds = CGRect(origin: .zero, size: size)
        let strip = CIImage(color: .red).cropped(to: CGRect(x: 55, y: 0, width: 40, height: 80))
        let input = strip.composited(over: CIImage(color: .blue)).cropped(to: bounds)
        func draw(_ time: Double, speed: Double = 1, angle: Double = 0, phase: Double = 0) throws -> CIImage {
            let values: Object = ["size": 0.45, "speed": speed, "angle": angle, "phase": phase, "ratio": 1.2]
            let spin = try SurfaceEffect(kind: .spin, passes: [["constantshadervalues": values]],
                                         bindings: Bindings([:]), resources: resources)
            return try spin.apply(to: input, time: time, spectrum: [], pointer: .zero, previousLayers: [:])
        }
        let stationary = try draw(0, angle: .pi)
        XCTAssertEqual(pixel(stationary, 70, 40), [255, 0, 0, 255])
        let quarter = try draw(.pi / 2)
        XCTAssertEqual(pixel(quarter, 50, 60), [255, 0, 0, 255])
        XCTAssertEqual(pixel(quarter, 70, 40), [0, 0, 255, 255])
        XCTAssertEqual(pixel(try draw(0, phase: 0.25), 50, 60), pixel(quarter, 50, 60))
        XCTAssertEqual(pixel(try draw(.pi / 2, speed: -1), 50, 20), [255, 0, 0, 255])
        XCTAssertEqual(pixel(try draw(2 * .pi / 20, speed: -20), 70, 40), [255, 0, 0, 255])
    }

    func testColorPulseStartsDarkAndUsesThresholdsPhaseAndUnclippedAmount() throws {
        try requireMetal()
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        let source = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: size))
        func sample(_ time: Double, phase: Double = 0, bounds: String = "0 1", mask: String = "white.png") throws -> Int {
            let controls: Object = ["amount": 1.5, "speed": 1, "phase": phase, "bounds": bounds, "power": 1,
                                    "tintlow": "0 0 0", "tinthigh": "0.4 0.4 0.4", "noiseamount": 0]
            let pass: Object = ["constantshadervalues": controls, "textures": [NSNull(), NSNull(), mask]]
            let pulse = try SurfaceEffect(kind: .pulse, passes: [pass], bindings: Bindings([:]), resources: resources)
            let image = try pulse.apply(to: source, time: time, spectrum: [], pointer: .zero, previousLayers: [:])
            let rgba = pixel(image, 50, 40)
            XCTAssertEqual(rgba[3], 255)
            return Int(rgba[0])
        }
        XCTAssertEqual(try sample(0), 0)
        XCTAssertEqual(try sample(.pi), 153, accuracy: 2)
        XCTAssertEqual(try sample(2 * .pi), 0)
        XCTAssertEqual(try sample(0, phase: .pi / 2), 77, accuracy: 2)
        // At one sixth of the cycle, the raw wave is 0.25. Its eased
        // value is 0.15625, or zero if the lower threshold is raised.
        XCTAssertEqual(try sample(.pi / 3), 24, accuracy: 2)
        XCTAssertEqual(try sample(.pi / 3, bounds: "0.25 0.75"), 0)
        XCTAssertEqual(try sample(0, mask: "blue.png"), 255)
    }

    func testMaskedAudioPulseReplacesTheOscillatorAndRespectsCoverage() throws {
        try requireMetal()
        func pulse(mask: String) throws -> SceneComposition {
            let pass: Object = ["textures": [NSNull(), NSNull(), mask],
                                "combos": ["AUDIOPROCESSING": 1, "PULSEALPHA": 1, "PULSECOLOR": 0],
                                "constantshadervalues": ["amount": 3, "speed": 1, "audioamount": 1]]
            let effect: Object = ["file": "effects/pulse/effect.json", "passes": [pass]]
            return try composition([base, ["image": "red.png", "size": "100 80", "effects": [effect]]])
        }
        let scene = try pulse(mask: "white.png")
        XCTAssertTrue(scene.usesSpectrum)
        XCTAssertFalse(scene.isStatic)
        let samples = [Float](repeating: 1, count: 128)
        let silent = try scene.frame(at: 0, size: size, pointer: nil)
        let loud = try scene.frame(at: 0, size: size, pointer: nil, spectrum: samples)
        let peak = try scene.frame(at: .pi / 2, size: size, pointer: nil, spectrum: samples)
        XCTAssertEqual(pixel(silent, 50, 40), [0, 0, 255, 255])
        XCTAssertEqual(pixel(loud, 50, 40), [255, 0, 0, 255])
        XCTAssertEqual(pixel(peak, 50, 40), pixel(loud, 50, 40))
        let masked = try pulse(mask: "blue.png").frame(at: 0, size: size, pointer: nil, spectrum: [])
        XCTAssertEqual(pixel(masked, 50, 40), [255, 0, 0, 255])
    }

    func testColorPulseUsesTheSelectedSignalBeforeApplyingItsBlend() throws {
        try requireMetal()
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        let source = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: size))
        func sample(_ combos: Object, _ spectrum: [Float], time: Double = 0) throws -> Int {
            let controls: Object = ["tintlow": "0.25 0 0", "tinthigh": "0.375 0 0",
                                    "audioamount": 1.5, "frequencymin": 3, "frequencymax": 5,
                                    "speed": 1, "amount": 3, "noiseamount": 0.25, "power": 0.5]
            let pass: Object = ["combos": combos, "constantshadervalues": controls,
                                "textures": [NSNull(), "white.png", "white.png"]]
            let pulse = try SurfaceEffect(kind: .pulse, passes: [pass], bindings: Bindings([:]), resources: resources)
            let image = try pulse.apply(to: source, time: time, spectrum: spectrum, pointer: .zero, previousLayers: [:])
            return Int(pixel(image, 50, 40)[0])
        }
        var samples = [Float](repeating: 0, count: 128)
        for i in 12..<24 { samples[i] = 1; samples[64 + i] = 1 }
        let audio: Object = ["AUDIOPROCESSING": 3]
        XCTAssertEqual(try sample(audio, []), 64, accuracy: 2)
        XCTAssertEqual(try sample(audio, samples), 207, accuracy: 2)
        XCTAssertEqual(try sample(audio, samples, time: .pi), 207, accuracy: 2)
        XCTAssertEqual(try sample(["AUDIOPROCESSING": 3, "BLENDMODE": 0], samples), 112, accuracy: 2)
        // At the low point of the time envelope, the white field contributes
        // 0.25 energy before the square root. The resulting blend is 50%.
        XCTAssertEqual(try sample([:], []), 112, accuracy: 2)
    }

    func testLegacyPulseKeepsZeroAmountAndColorOnlyDoesNotDimWhite() throws {
        try requireMetal()
        let path = try write("scene.json", ["objects": [base]])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let red = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: size))
        func sample(_ values: Object, flags: Object = [:]) throws -> UInt8 {
            let pass: Object = ["constantshadervalues": values, "combos": flags]
            let pulse = try SurfaceEffect(kind: .pulse, passes: [pass], bindings: Bindings([:]), resources: resources)
            let image = try pulse.apply(to: red, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
            return pixel(image, 50, 40)[0]
        }
        XCTAssertEqual(try sample(["ui_editor_properties_pulse_amount": 0]), 255)
        XCTAssertEqual(try sample(["ui_editor_properties_pulse_bounds": "0 0"]), 0)
        XCTAssertEqual(try sample(["ui_editor_properties_pulse_bounds": "0 0", "bounds": "1 1"]), 255)
        XCTAssertEqual(try sample(["bounds": "0 0"], flags: ["PULSEALPHA": 0, "PULSECOLOR": 1]), 255)
        XCTAssertEqual(try sample(["bounds": "0 0"], flags: ["PULSEALPHA": 0]), 255)
    }

    func testRippleSamplesTheOriginalGridAtTheDisplacedPosition() throws {
        try requireMetal()
        let black: [UInt8] = [0, 0, 0, 255], white: [UInt8] = [255, 255, 255, 255]
        let bytes = Data(Array(repeating: black + white + white + black, count: 50 * 160).joined())
        let rgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let stripes = CIImage(bitmapData: bytes, bytesPerRow: 800, size: CGSize(width: 200, height: 160),
                              format: .RGBA8, colorSpace: rgb)
        try context.writePNGRepresentation(of: stripes, to: directory.appendingPathComponent("pairs.png"),
                                           format: .RGBA8, colorSpace: rgb)
        let slope = CIImage(color: CIColor(red: 1, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        try context.writePNGRepresentation(of: slope, to: directory.appendingPathComponent("slope.png"),
                                           format: .RGBA8, colorSpace: rgb)
        // At 2:1 each undistorted pair averages to gray. Sampling half a
        // source texel to the right resolves alternating white and black.
        let pass: Object = ["textures": [NSNull(), "white.png", "slope.png"],
                            "constantshadervalues": ["ripplestrength": 0.05]]
        let effect: Object = ["file": "effects/waterripple/effect.json", "passes": [pass]]
        let layer: Object = ["image": "pairs.png", "size": "200 160", "scale": "0.5 0.5 1",
                             "origin": "50 40 0", "effects": [effect]]
        let graph = try composition([layer])
        let output = try graph.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(Int(pixel(output, 50, 40)[0]), 255, accuracy: 2)
        XCTAssertEqual(Int(pixel(output, 51, 40)[0]), 0, accuracy: 2)
    }

    func testReducedRippleFiltersFineDetailsBeforeDisplacingTheSurface() throws {
        try requireMetal()
        let white: [UInt8] = [255, 255, 255, 255], black: [UInt8] = [0, 0, 0, 255]
        let stripe = white + black + black + white
        let bytes = Data(Array(repeating: stripe, count: 100 * 320).joined())
        let rgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = CIImage(bitmapData: bytes, bytesPerRow: 1600, size: CGSize(width: 400, height: 320),
                            format: .RGBA8, colorSpace: rgb)
        try context.writePNGRepresentation(of: image, to: directory.appendingPathComponent("stripes.png"),
                                           format: .RGBA8, colorSpace: rgb)
        let effect: Object = ["file": "effects/waterripple/effect.json",
                              "passes": [["constantshadervalues": ["ripplestrength": 0.1]]]]
        let resources = SceneResources(try SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        let ripple = try XCTUnwrap(LayerEffect(effect, bindings: Bindings([:]), resources: resources))
        XCTAssertTrue(ripple.samplesSource(at: 0.51))
        XCTAssertFalse(ripple.samplesSource(at: 0.5))
        XCTAssertFalse(ripple.samplesSource(at: 0.49))
        let layer: Object = ["image": "stripes.png", "size": "100 80", "effects": [effect]]
        let graph = try composition([layer])
        for time in [0.0, 0.5] {
            let output = try graph.frame(at: time, size: size, pointer: nil)
            XCTAssertEqual(Int(pixel(output, 50, 40)[0]), 128, accuracy: 2)
        }
    }

    func testCloudMotionReadsPackedNoiseAndMasksBothEndsOfTheLookup() throws {
        try requireMetal()
        let bounds = CGRect(origin: .zero, size: size)
        let right = CGRect(x: 50, y: 0, width: 50, height: 80)
        let source = CIImage(color: .red).cropped(to: right).composited(over: CIImage(color: .black).cropped(to: bounds))
        let packed = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 0.25)).cropped(to: bounds)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("materials/util"),
                                                withIntermediateDirectories: true)
        for (image, name) in [(packed, "materials/util/perlin_256.png"), (source, "bank.png")] {
            try context.writePNGRepresentation(of: image, to: directory.appendingPathComponent(name), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        }
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        func sample(_ x: Int, direction: Double = .pi / 2, mask: String = "", field: String = "") throws -> UInt8 {
            let settings: Object = ["ui_editor_properties_amount": 0.1, "ui_editor_properties_direction": direction]
            let pass: Object = ["textures": [NSNull(), mask, field], "constantshadervalues": settings]
            let effect = try SurfaceEffect(kind: .cloudmotion, passes: [pass], bindings: Bindings([:]), resources: resources)
            let output = try effect.apply(to: source, time: 1, spectrum: [], pointer: .zero, previousLayers: [:])
            return pixel(output, x, 40)[0]
        }
        // A full red noise channel moves a vertical boundary ten pixels
        // right even when the unrelated fourth channel is only 25%.
        XCTAssertEqual(try sample(59), 0)
        XCTAssertEqual(try sample(60), 255)
        XCTAssertEqual(try sample(55, direction: 0), 255)
        XCTAssertEqual(try sample(55, mask: "bank.png"), 255)
        XCTAssertEqual(try sample(45, field: "blue.png"), 255)
        XCTAssertEqual(try sample(45, mask: "bank.png", field: "blue.png"), 0)
    }

    func testWaterMaterialsResolvePackagedAndInstalledDefaultsWithoutOverrides() throws {
        try requireMetal()
        let manager = FileManager.default
        for name in ["effects/waterripple/materials/effects/waterripplenormal.png",
                     "materials/effects/waterflowphase.png"] {
            let dest = directory.appendingPathComponent(name)
            try manager.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: directory.appendingPathComponent("red.png"), to: dest)
        }
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        let source = CIImage(color: .red).cropped(to: CGRect(x: 50, y: 0, width: 50, height: 80))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
        func sample(_ kind: SurfaceEffect.Kind, _ x: Int, map: String = "") throws -> UInt8 {
            let pass: Object = ["textures": [NSNull(), "white.png", map], "constantshadervalues": ["ripplestrength": 0.25]]
            let effect = try SurfaceEffect(kind: kind, passes: [pass], bindings: Bindings([:]), resources: resources)
            let output = try effect.apply(to: source, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
            return pixel(output, x, 40)[0]
        }
        XCTAssertEqual(try sample(.waterripple, 46), 255)
        XCTAssertEqual(try sample(.waterripple, 46, map: "blue.png"), 0)
        XCTAssertEqual(Int(try sample(.waterflow, 49)), 128, accuracy: 2)
        XCTAssertEqual(try sample(.waterflow, 49, map: "blue.png"), 0)
    }

    func testWaterFlowDetectsEarlyControlLayoutsAndKeepsTheirLinearWeights() throws {
        let archive = try SceneArchive(manifestURL: write("scene.json", ["objects": [base]]))
        let path = directory.appendingPathComponent("shaders/effects/waterflow.frag")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertEqual(SurfaceWater.flowStyle(in: archive), .feathered)
        for (scale, style) in [(1, SurfaceWater.FlowStyle.single), (2, .linear)] {
            let lines = try ["speed": 1, "strength": 1, "phasescale": scale].map { key, value in
                let bytes = try JSONSerialization.data(withJSONObject: ["material": key, "default": value] as Object)
                return "// " + String(decoding: bytes, as: UTF8.self)
            }
            try lines.joined(separator: "\r\n").write(to: path, atomically: true, encoding: .utf8)
            XCTAssertEqual(SurfaceWater.flowStyle(in: archive), style)
        }
        var values = [SIMD4<Float>](repeating: .zero, count: 12)
        values[0].y = 0.125
        values[1].x = 1
        values[4].x = 0.4
        SurfaceWater.flow(into: &values, style: .linear)
        XCTAssertEqual(values[5].z, 0.75)
        XCTAssertEqual(values[6].z, 0.25)
        SurfaceWater.flow(into: &values, style: .feathered)
        XCTAssertGreaterThan(values[5].z, 0.9)
        XCTAssertLessThan(values[6].z, 0.1)
    }

    func testWaterRippleNormalStrengthMaskProjectionAndHighlight() throws {
        try requireMetal()
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        let source = CIImage(color: .red).cropped(to: CGRect(x: 50, y: 0, width: 50, height: 80))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
        func sample(_ mask: String, _ x: Int, specular: Bool = false) throws -> [UInt8] {
            let pass: Object = ["constantshadervalues": ["ripplestrength": 0.25, "ripplespecularcolor": "0 1 0"],
                                "textures": [NSNull(), mask, "red.png"],
                                "combos": ["PERSPECTIVE": 1, "SPECULAR": specular ? 1 : 0]]
            let effect = try SurfaceEffect(kind: .waterripple, passes: [pass], bindings: Bindings([:]), resources: resources)
            let image = try effect.apply(to: source, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
            return pixel(image, x, 40)
        }
        // Two eastward red normals combine to (2,-2,-1), moving the
        // horizontal lookup by 100 * (2/3) * 0.25² = 4.17 pixels.
        XCTAssertEqual(try sample("white.png", 46)[0], 255)
        XCTAssertEqual(try sample("white.png", 44)[0], 0)
        XCTAssertEqual(try sample("blue.png", 46)[0], 0)
        XCTAssertGreaterThan(try sample("white.png", 46, specular: true)[1], 80)
    }

    func testWaterFlowPhaseMapSelectsStaggeredPairs() throws {
        try requireMetal()
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", ["objects": [base]])))
        let source = CIImage(color: .red).cropped(to: CGRect(x: 50, y: 0, width: 50, height: 80))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
        func sample(_ phase: String, time: Double) throws -> UInt8 {
            let effect = try SurfaceEffect(kind: .waterflow, passes: [
                ["textures": [NSNull(), "red.png", phase]]
            ], bindings: Bindings([:]), resources: resources)
            let output = try effect.apply(to: source, time: time, spectrum: [], pointer: .zero, previousLayers: [:])
            return pixel(output, 49, 40)[0]
        }
        XCTAssertEqual(try sample("blue.png", time: 0), 0)
        XCTAssertEqual(Int(try sample("white.png", time: 0)), 128, accuracy: 2)
        XCTAssertEqual(Int(try sample("blue.png", time: 0.25)), 128, accuracy: 2)
        XCTAssertEqual(try sample("white.png", time: 0.25), 0)
        XCTAssertEqual(try sample("white.png", time: 1), try sample("white.png", time: 0))
    }

    func testWaterScrollIsIndependentOfOpposingAnimationClocks() {
        var values = [SIMD4<Float>](repeating: .zero, count: 12)
        values[0].y = 4
        values[1].x = 0.25
        values[5].x = 0.5
        SurfaceWater.ripple(into: &values)
        XCTAssertEqual(values[11], SIMD4(0.25, 1.25, -0.25, 0.75))
        values[4].x = .pi / 2
        SurfaceWater.ripple(into: &values)
        XCTAssertEqual(values[11].x, -0.75, accuracy: 0.0001)
        XCTAssertEqual(values[11].w, -0.25, accuracy: 0.0001)
    }

    func testWaterOverlayWavesRespectMaskStrengthClockAndBorders() throws {
        try requireMetal()
        let path = try write("scene.json", ["objects": [base]])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
        let source = CIImage(color: .white).cropped(to: CGRect(x: 2, y: 0, width: 318, height: 360))
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        func overlay(_ strength: Double = 1, speed: Double = 1, mask: String? = nil) throws -> SurfaceEffect {
            var pass: Object = ["constantshadervalues": ["strength": strength, "scale": 0.666, "animationspeed": speed]]
            if let mask { pass["textures"] = [NSNull(), mask] }
            return try SurfaceEffect(kind: .wateroverlay, passes: [pass], bindings: Bindings([:]), resources: resources)
        }
        func render(_ effect: SurfaceEffect, at time: Double = 0) throws -> CIImage {
            try effect.apply(to: source, time: time, spectrum: [], pointer: .zero, previousLayers: [:])
        }
        let water = try overlay()
        let paused = try overlay(speed: 0)
        XCTAssertFalse(water.isStatic)
        XCTAssertTrue(paused.isStatic)
        XCTAssertTrue(try overlay(0).isStatic)
        let still = try render(water)
        XCTAssertLessThan(pixel(still, 315, 290)[0], 5)
        XCTAssertGreaterThan(pixel(try render(overlay(0)), 315, 290)[0], 250)
        XCTAssertGreaterThan(pixel(try render(overlay(mask: "blue.png")), 315, 290)[0], 250)
        XCTAssertLessThan(pixel(try render(overlay(mask: "white.png")), 315, 290)[0], 5)
        let later = try render(water, at: 2)
        let frozen = try render(paused, at: 2)
        func boundary(_ image: CIImage) -> [UInt8] { (300...340).map { pixel(image, $0, 290)[0] } }
        XCTAssertEqual(boundary(still), boundary(frozen))
        XCTAssertNotEqual(boundary(still), boundary(later))
        XCTAssertEqual(pixel(still, 0, 290), pixel(source, 0, 290))
    }

    func testWaterOverlayRejectsUnsupportedInputs() throws {
        XCTAssertThrowsError(try WaterOverlay.validate([[:], [:]]))
        XCTAssertThrowsError(try WaterOverlay.validate([["textures": [NSNull(), NSNull(), "extra"]]]))
        XCTAssertThrowsError(try WaterOverlay.validate([["combos": ["MASK": 1]]]))
        XCTAssertThrowsError(try WaterOverlay.validate([["constantshadervalues": ["unknown": 2]]]))
        XCTAssertThrowsError(try WaterOverlay.validate([["shader": "custom"]]))
    }

    func testRippleScaleAliasAndIndependentScrollClock() throws {
        try requireMetal()
        let path = try write("scene.json", ["objects": [base]])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let blue = CIImage(color: .blue).cropped(to: CGRect(origin: .zero, size: size))
        let stripe = CIImage(color: .red).cropped(to: CGRect(x: 50, y: 0, width: 50, height: 80))
        let source = stripe.composited(over: blue)
        let normal = "effects/waterripplenormal.png"
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("effects"), withIntermediateDirectories: true)
        // The packaged normal is also the default when slots are omitted.
        // A nonuniform field makes scale changes observable in both cases.
        try context.writePNGRepresentation(of: source, to: directory.appendingPathComponent(normal), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        func ripple(_ values: Object, textures: [Any]? = nil) throws -> SurfaceEffect {
            var pass: Object = ["constantshadervalues": values]
            pass["textures"] = textures
            return try SurfaceEffect(kind: .waterripple, passes: [pass], bindings: Bindings([:]), resources: resources)
        }
        func sample(_ values: Object) throws -> [UInt8] {
            let effect = try ripple(values.merging(["ripplestrength": 1]) { old, _ in old })
            let image = try effect.apply(to: source, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
            return pixel(image, 49, 40)
        }
        let legacy = "ui_editor_properties_ripple_scale"
        XCTAssertEqual(try sample([legacy: 0]), try sample(["scale": 0]))
        XCTAssertNotEqual(try sample([legacy: 0]), try sample(["scale": 1]))
        XCTAssertEqual(try sample([legacy: 0, "scale": 1]), try sample(["scale": 1]))
        for slots: [Any] in [[NSNull(), normal, "red.png"], [NSNull(), "red.png", normal]] {
            XCTAssertTrue(try ripple(["animationspeed": 0], textures: slots).isStatic)
            XCTAssertFalse(try ripple(["animationspeed": 0, "scrollspeed": 1], textures: slots).isStatic)
            let effect = try ripple(["ripplestrength": 1], textures: slots)
            let image = try effect.apply(to: source, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
            XCTAssertEqual(pixel(image, 49, 40), [255, 0, 0, 255])
        }
    }

    func testVHSKeepsBlackAndWhiteAndBoundsMidtoneNoiseAcrossBothPaths() throws {
        try requireMetal()
        let path = try write("scene.json", ["objects": [base]])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let identity = try SurfaceEffect(kind: .waterripple, passes: [
            ["constantshadervalues": ["ripplestrength": 0]]
        ], bindings: Bindings([:]), resources: resources)
        func sample(_ gray: CGFloat, mask: String? = nil, fused: Bool = false) throws -> Int {
            var pass: Object = ["constantshadervalues": ["strength": 1, "distortionwidth": 0, "chromatic": 0]]
            if let mask { pass["textures"] = [NSNull(), "blue.png", mask] }
            let effect = try SurfaceEffect(kind: .vhs, passes: [pass], bindings: Bindings([:]), resources: resources)
            let color = CIColor(red: gray, green: gray, blue: gray)
            let source = CIImage(color: color).cropped(to: CGRect(origin: .zero, size: size))
            let output = try effect.apply(to: source, time: 0, spectrum: [], pointer: .zero,
                                          previousLayers: [:], following: fused ? [identity] : [])
            return Int(pixel(output, 50, 40)[0])
        }
        XCTAssertEqual(try sample(0), 0)
        XCTAssertEqual(try sample(1), 255)
        let middle = try sample(0.5)
        XCTAssertTrue((119...130).contains(middle))
        XCTAssertEqual(try sample(0.5, fused: true), middle, accuracy: 1)
        XCTAssertEqual(try sample(0.5, mask: "blue.png"), 128, accuracy: 1)
        XCTAssertEqual(try sample(0.5, mask: "white.png"), 120, accuracy: 2)
    }

    func testChromaticAberrationUsesTopLeftCentersAndAngles() throws {
        try requireMetal()
        let resources = SceneResources(try SceneArchive(manifestURL: write("scene.json", [:])))
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let dot = CIImage(color: .white).cropped(to: CGRect(x: 100, y: 100, width: 1, height: 1))
        let source = dot.composited(over: CIImage(color: .black).cropped(to: bounds))
        func frame(_ mode: Int) throws -> CIImage {
            let props: Object = ["ui_editor_properties_center": "0.5 0.75", "ui_editor_properties_direction": 0,
                                 "ui_editor_properties_strength": mode == 1 ? 1 : 4,
                                 "ui_editor_properties_center_falloff": mode == 1 ? 0 : 1]
            let pass: Object = ["constantshadervalues": props, "combos": ["MODE": mode]]
            let effect = try SurfaceEffect(kind: .fringe, passes: [pass], bindings: Bindings([:]), resources: resources)
            return try effect.apply(to: source, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
        }
        XCTAssertGreaterThan(pixel(try frame(0), 100, 98)[0], 225)
        XCTAssertGreaterThan(pixel(try frame(1), 100, 102)[0], 250)
        XCTAssertGreaterThan(pixel(try frame(2), 98, 100)[0], 225)
    }

    func testVHSSplitsChannelsAcrossAnEdgeAndTracksDropoutPolarity() throws {
        try requireMetal()
        let neutral = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        try context.writePNGRepresentation(of: neutral, to: directory.appendingPathComponent("neutral.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let resources = SceneResources(try SceneArchive(manifestURL: write("scene.json", [:])))
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 32)
        let left = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 32))
        let image = left.composited(over: CIImage(color: .black).cropped(to: bounds))
        func render(_ noise: String, split: Double, invert: Bool = true) throws -> CIImage {
            let values: Object = ["strength": noise == "neutral.png" ? 1.73 : 1,
                                  "chromatic": split, "distortionstrength": 0, "tracking": 0]
            let pass: Object = ["constantshadervalues": values, "textures": [NSNull(), noise],
                                "combos": ["INVERTARTIFACTS": invert ? 1 : 0]]
            let tape = try SurfaceEffect(kind: .vhs, passes: [pass], bindings: Bindings([:]), resources: resources)
            return try tape.apply(to: image, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
        }
        let aligned = try render("neutral.png", split: 0)
        XCTAssertEqual(pixel(aligned, 639, 16), [255, 255, 255, 255])
        XCTAssertEqual(pixel(aligned, 640, 16), [0, 0, 0, 255])
        let separated = try render("neutral.png", split: 0.23)
        XCTAssertLessThan(pixel(separated, 638, 16)[0], 2)
        XCTAssertGreaterThan(pixel(separated, 638, 16)[1], 253)
        XCTAssertGreaterThan(pixel(separated, 640, 16)[2], 253)
        XCTAssertLessThan(pixel(try render("white.png", split: 0), 500, 16)[0], 2)
        XCTAssertGreaterThan(pixel(try render("white.png", split: 0, invert: false), 500, 16)[0], 253)
    }

    func testVHSFiltersCompressedScanLinesBeforeThresholdingDropouts() throws {
        try requireMetal()
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var rows = Data()
        for row in 0..<128 {
            let value: UInt8 = row % 4 < 2 ? 255 : 0
            rows.append(contentsOf: Array(repeating: [value, value, value, 255], count: 128).joined())
        }
        let bounds = CGRect(x: 0, y: 0, width: 128, height: 128)
        let stripes = CIImage(bitmapData: rows, bytesPerRow: 512, size: bounds.size, format: .RGBA8, colorSpace: space)
        try context.writePNGRepresentation(of: stripes, to: directory.appendingPathComponent("stripes.png"),
                                           format: .RGBA8, colorSpace: space)
        let resources = SceneResources(try SceneArchive(manifestURL: write("scene.json", [:])))
        let values: Object = ["strength": 1, "scale": 1, "artifacts": 2.25, "tracking": 0, "distortionstrength": 0]
        let pass: Object = ["constantshadervalues": values, "textures": [NSNull(), "stripes.png"]]
        let tape = try SurfaceEffect(kind: .vhs, passes: [pass], bindings: Bindings([:]), resources: resources)
        XCTAssertTrue(tape.samplesSource(at: 0.5))
        let frame = try tape.apply(to: CIImage(color: .black).cropped(to: bounds), time: 0,
                                   spectrum: [], pointer: .zero, previousLayers: [:])
        // A ten-texel footprint covers multiple periods. Grain can lift
        // black slightly, but no row should trigger a white dropout.
        let peak = (0..<128).map { pixel(frame, 64, $0)[0] }.max() ?? 255
        XCTAssertLessThan(peak, 48)
    }

    func testPackedFilmGrainUsesRGBIndependentlyOfAlpha() throws {
        try requireMetal()
        let resources = SceneResources(try SceneArchive(manifestURL: write("scene.json", [:])))
        let backdrop = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(origin: .zero, size: size))
        func render(_ alpha: CGFloat, name: String) throws -> Int {
            let noise = CIImage(color: CIColor(red: 0.75, green: 0.75, blue: 0.75, alpha: alpha))
                .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
            try context.writePNGRepresentation(of: noise, to: directory.appendingPathComponent(name),
                                               format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
            let pass: Object = ["textures": [NSNull(), name], "constantshadervalues": ["strength": 1]]
            let grain = try SurfaceEffect(kind: .filmgrain, passes: [pass], bindings: Bindings([:]), resources: resources)
            let image = try grain.apply(to: backdrop, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
            return Int(pixel(image, 10, 20)[0])
        }
        let opaque = try render(1, name: "opaque.png")
        XCTAssertGreaterThan(opaque, 140)
        XCTAssertEqual(try render(0.25, name: "packed.png"), opaque, accuracy: 3)
    }

    func testCloudSecondFieldScrollsAtItsOwnSpeedAndUsesSmoothness() throws {
        try requireMetal()
        let folder = directory.appendingPathComponent("materials/util")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let strip = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 16))
        let field = strip.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16)))
        try context.writePNGRepresentation(of: field, to: folder.appendingPathComponent("clouds_256.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let resources = SceneResources(try SceneArchive(manifestURL: write("scene.json", [:])))
        let backdrop = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        func effect(_ smoothness: Double, scale: String = "1 1 1 1") throws -> SurfaceEffect {
            let pass: Object = ["constantshadervalues": ["scale": scale, "speed": "0 0.4", "smoothness": smoothness]]
            return try SurfaceEffect(kind: .clouds, passes: [pass], bindings: Bindings([:]), resources: resources)
        }
        func red(_ clouds: SurfaceEffect, _ t: Double) throws -> Int {
            let image = try clouds.apply(to: backdrop, time: t, spectrum: [], pointer: .zero, previousLayers: [:])
            // Stay a texel away from the linear repeat seam in both fields.
            return Int(pixel(image, 16, 26)[0])
        }
        let clouds = try effect(0)
        XCTAssertFalse(clouds.isStatic)
        XCTAssertEqual(try red(clouds, 0), 255, accuracy: 1)
        XCTAssertEqual(try red(clouds, 1), 0, accuracy: 1)
        // The second field turns a quarter turn. Its vertical scale controls
        // which side of the strip we sample as the field scrolls.
        XCTAssertEqual(try red(effect(0, scale: "1 1 1 0.75"), 1), 255, accuracy: 1)
        XCTAssertEqual(try red(effect(0, scale: "1 1 0.5 1"), 1), 0, accuracy: 1)
        XCTAssertEqual(try red(effect(4), 0), 32, accuracy: 3)
        XCTAssertEqual(try red(clouds, 2.5), 255, accuracy: 1)

        // Half a vertical repeat must show the top of the field. Reflecting
        // just the velocity selects the opposite half even at time zero.
        let half = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 8))
            .composited(over: CIImage(color: .black).cropped(to: field.extent))
        try context.writePNGRepresentation(of: half, to: directory.appendingPathComponent("half.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let vertical: Object = ["textures": [NSNull(), "half.png"],
                                "constantshadervalues": ["scale": "1 0.5 1 0.5", "speed": "-1 -1"]]
        let scroll = try SurfaceEffect(kind: .clouds, passes: [vertical], bindings: Bindings([:]), resources: resources)
        XCTAssertEqual(try red(scroll, 0), 0, accuracy: 1)
        XCTAssertEqual(try red(scroll, 1), 255, accuracy: 1)
    }

    func testCloudThresholdFeatherAndShadingAreIndependent() throws {
        try requireMetal()
        let noise = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        try context.writePNGRepresentation(of: noise, to: directory.appendingPathComponent("noise.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let path = try write("scene.json", [:])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let backdrop = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        func sample(_ values: Object, _ flags: Object = [:]) throws -> [UInt8] {
            let pass: Object = ["textures": [NSNull(), "noise.png"], "constantshadervalues": values, "combos": flags]
            let effect = try SurfaceEffect(kind: .clouds, passes: [pass], bindings: Bindings([:]), resources: resources)
            let image = try effect.apply(to: backdrop, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
            return pixel(image, 10, 20)
        }
        XCTAssertEqual(Int(try sample([:])[0]), 32, accuracy: 2)
        XCTAssertEqual(Int(try sample(["smoothness": 0])[0]), 32, accuracy: 2)
        XCTAssertEqual(Int(try sample(["feather": 0.1])[0]), 64, accuracy: 2)
        XCTAssertEqual(Int(try sample(["threshold": 0.5])[0]), 0)
        XCTAssertEqual(Int(try sample([:], ["SHADING": 0])[0]), 128, accuracy: 3)
        let colors: Object = ["alpha": 0.5, "colorstart": "1 0 0", "colorend": "0 0 1"]
        let tint = try sample(colors, ["SHADING": 0])
        XCTAssertEqual(Int(tint[0]), 16, accuracy: 2)
        XCTAssertEqual(Int(tint[2]), 48, accuracy: 2)
        XCTAssertEqual(Int(try sample([:], ["WRITEALPHA": 1])[3]), 128, accuracy: 3)
    }

    func testBlendModesUseStraightComponentsAndReturnPremultipliedColor() throws {
        try requireMetal()
        let path = try write("scene.json", [:])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        func solid(_ value: CGFloat, alpha: CGFloat = 1) -> CIImage {
            CIImage(color: CIColor(red: value, green: value, blue: value, alpha: alpha))
                .cropped(to: CGRect(origin: .zero, size: size))
        }
        func sample(_ mode: Int, _ back: CGFloat = 0.25, _ front: CGFloat = 0.5,
                    alpha: CGFloat = 1, amount: Double = 1) throws -> [UInt8] {
            let pass: Object = ["textures": [NSNull(), "_rt_ImageLayerComposite_5_a"],
                                "combos": ["BLENDMODE": mode], "constantshadervalues": ["multiply": amount]]
            let op = try SurfaceEffect(kind: .blend, passes: [pass], bindings: Bindings([:]), resources: resources)
            return pixel(try op.apply(to: solid(back), time: 0, spectrum: [], pointer: .zero,
                                      previousLayers: [5: solid(front, alpha: alpha)]), 1, 1)
        }
        for (mode, value) in [(0,128),(1,64),(2,32),(3,0),(4,0),(5,64),(6,128),(7,159),(8,128),
                              (9,191),(10,128),(11,64),(12,64),(13,64),(14,64),(15,64),(16,64),
                              (17,0),(18,64),(19,128),(20,0),(21,32),(22,85),(23,191),(24,96),(25,191),
                              (26,64),(27,64),(28,64),(29,128),(30,32),(31,191),(32,96)] {
            let pixel = try sample(mode)
            XCTAssertEqual(Int(pixel[0]), value, accuracy: 2, "mode \(mode)")
            XCTAssertEqual(pixel[3], 255)
        }
        XCTAssertEqual(Int(try sample(8, 0.25, 0)[0]), 64, accuracy: 1)
        XCTAssertEqual(Int(try sample(8, 0.25, 0.5, alpha: 0.5)[0]), 96, accuracy: 2)
        XCTAssertEqual(Int(try sample(9, 0.25, 0.5, alpha: 0)[0]), 64, accuracy: 1)
        XCTAssertEqual(Int(try sample(0, amount: 0)[0]), 64, accuracy: 1)
        XCTAssertEqual(Int(try sample(6, amount: 0.5)[0]), 96, accuracy: 2)
        XCTAssertEqual(Int(try sample(6, amount: 1.5)[0]), 159, accuracy: 2)
        XCTAssertEqual(Int(try sample(6, 0.25, 0.125, amount: 1.5)[0]), 64, accuracy: 2)
    }

    func testBlendTransformsUseArtworkPixelsAndClipUnlessRepeating() throws {
        try requireMetal()
        let path = try write("scene.json", [:])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let bounds = CGRect(origin: .zero, size: size)
        let base = CIImage(color: .red).cropped(to: bounds)
        let overlay = CIImage(color: .blue).cropped(to: bounds)
        func render(transform: Int = 1, tiled: Int = 0, scale: Double = 1) throws -> CIImage {
            let pass: Object = [
                "textures": [NSNull(), "_rt_ImageLayerComposite_5_a"],
                "combos": ["TRANSFORMUV": transform, "TRANSFORMREPEAT": tiled],
                "constantshadervalues": ["blendoffset": "100 80", "blendscale": scale] as Object
            ]
            let effect = try SurfaceEffect(kind: .blend, passes: [pass], bindings: Bindings([:]), resources: resources)
            return try effect.apply(to: base, time: 0, spectrum: [], pointer: .zero, previousLayers: [5: overlay],
                                    artworkSize: CGSize(width: 400, height: 320))
        }
        // The shader runs at quarter resolution. The overlay moves 25
        // output pixels right and 20 down from the top of the artwork.
        let shifted = try render()
        XCTAssertEqual(pixel(shifted, 20, 40), [255, 0, 0, 255])
        XCTAssertEqual(pixel(shifted, 30, 55), [0, 0, 255, 255])
        XCTAssertEqual(pixel(shifted, 30, 65), [255, 0, 0, 255])
        XCTAssertEqual(pixel(try render(scale: 0.5), 45, 12), [255, 0, 0, 255])
        XCTAssertEqual(pixel(try render(tiled: 1), 12, 70), [0, 0, 255, 255])
        XCTAssertEqual(pixel(try render(transform: 0), 12, 70), [0, 0, 255, 255])
    }

    func testBlendReadsHiddenLayerInEitherOrderAndRejectsCyclesAndUnknownRenderTargets() throws {
        try requireMetal()
        func overlay(_ key: String) -> Object {
            let pass: Object = ["textures": [NSNull(), key]]
            let effect: Object = ["file": "effects/blend/effect.json", "passes": [pass]]
            return ["image": "red.png", "id": 2, "size": "100 80", "effects": [effect]]
        }
        let layer = overlay("_rt_ImageLayerComposite_1_a")
        let scene = try composition([base, layer])
        XCTAssertEqual(pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40), [0, 0, 255, 255])
        var hidden = base
        hidden["visible"] = false
        let forward = try composition([layer, hidden])
        XCTAssertEqual(pixel(try forward.frame(at: 0, size: size, pointer: nil), 50, 40), [0, 0, 255, 255])
        var cycle = overlay("_rt_ImageLayerComposite_2_a")
        cycle["id"] = 1
        XCTAssertThrowsError(try composition([layer, cycle]))
        XCTAssertThrowsError(try composition([base, overlay("_rt_ImageLayerComposite_2_a")]))
        XCTAssertThrowsError(try composition([base, overlay("_rt_unknown")]))
    }

    func testTrailAndFinalSurfaceRetainHistoryAndOutputSeparately() throws {
        try requireMetal()
        let path = try write("scene.json", ["objects": [base]])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let tint: Object = ["file": "effects/tint/effect.json", "passes": [Object()]]
        let trail: Object = ["file": "effects/motionblur/effect.json", "passes": [Object(), ["id": 2]]]
        let scroll: Object = ["file": "effects/scroll/effect.json", "passes": [Object()]]
        func retained(_ specs: [Object]) throws -> Int {
            let bindings = try Bindings([:], sceneScriptEnabled: true)
            let effects = try specs.map { try XCTUnwrap(LayerEffect($0, bindings: bindings, resources: resources)) }
            return LayerEffect.retainedPasses(LayerEffect.coalesce(effects))
        }
        XCTAssertEqual(try retained([tint, trail, scroll]), 2)
        XCTAssertEqual(try retained([trail, scroll]), 2)
        XCTAssertEqual(try retained([tint, trail, trail, scroll]), 4)
        var conditional = scroll
        conditional["visible"] = ["script": "export function update(){ return engine.runtime > 1; }", "value": true]
        XCTAssertEqual(try retained([tint, trail, conditional]), 3)
    }

    func testOnlyAvailableEffectCheckpointRespectsAnimatedDepthSeparator() throws {
        try requireMetal()
        let tint: Object = ["file": "effects/tint/effect.json", "passes": [Object()]]
        let flat: Object = ["image": "white.png", "size": "100 80", "effects": [tint]]
        var lit = flat, separator = flat
        lit["lighting"] = true
        separator["alpha"] = ["value": 1, "animation": ["frames": 20, "fps": 10, "mode": "mirror",
            "keyframes": [["frame": 0, "value": 1], ["frame": 10, "value": 0]]]]
        // Exactly 64 passes. The sole legal split is before the flat
        // separator. When it vanishes the two meshes must share depth.
        let objects = Array(repeating: flat, count: 31) + [lit, separator, lit] + Array(repeating: flat, count: 30)
        let scene = try composition(objects)
        XCTAssertEqual(pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40)[3], 255)
        XCTAssertThrowsError(try scene.frame(at: 1, size: size, pointer: nil)) { error in
            guard case SceneDrawingError.budget("layer effects") = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try composition(objects + [flat]))
    }

    func testTemporalBlurMixesPreviousSampleAndResetsOnSeek() throws {
        try requireMetal()
        let path = try write("scene.json", ["objects": [base]])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let pass: Object = ["textures": [NSNull(), "_rt_FullCompoBuffer1_3_4"],
                            "constantshadervalues": ["rate": 0.5]]
        let effect: Object = ["file": "effects/motionblur/effect.json", "passes": [pass, ["id": 2]]]
        let blur = try XCTUnwrap(LayerEffect(effect, bindings: Bindings([:]), resources: resources))
        let red = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: size))
        let blue = CIImage(color: .blue).cropped(to: red.extent)
        XCTAssertFalse(blur.isStatic)
        XCTAssertEqual(pixel(try blur.apply(to: red, time: 0, canvas: blue), 10, 10), [255, 0, 0, 255])
        let second = try blur.apply(to: blue, time: 1.0 / 60, canvas: blue)
        XCTAssertEqual(Int(pixel(second, 10, 10)[0]), 128, accuracy: 2)
        XCTAssertEqual(Int(pixel(second, 10, 10)[2]), 128, accuracy: 2)
        XCTAssertEqual(pixel(try blur.apply(to: blue, time: 0, canvas: blue), 10, 10), [0, 0, 255, 255])
        let bad: Object = ["textures": [NSNull(), "_rt_Unknown"]]
        XCTAssertThrowsError(try TemporalBlur([bad, [:]], bindings: Bindings([:]), resources: resources))
    }

    func testFusedSurfaceChainPreservesStageOrderAndVisibilityBarriers() throws {
        try requireMetal()
        let path = try write("scene.json", ["objects": [base]])
        let resources = SceneResources(try SceneArchive(manifestURL: path))
        let bindings = try Bindings([:])
        func effect(_ name: String, _ values: Object, mask: String? = nil) throws -> LayerEffect {
            var pass: Object = ["constantshadervalues": values]
            if let mask { pass["textures"] = [NSNull(), NSNull(), mask] }
            return try XCTUnwrap(LayerEffect(["file": "effects/\(name)/effect.json", "passes": [pass]],
                                              bindings: bindings, resources: resources))
        }
        let half = try effect("pulse", ["bounds": "0.5 0.5"], mask: "white.png")
        let noEffect = try effect("pulse", ["bounds": "0 0"], mask: "blue.png")
        let warp = try effect("waterwaves", ["strength": 0])
        let barrier = try effect("blur", ["radius": 1])
        XCTAssertEqual(LayerEffect.coalesce([half, barrier, noEffect]).count, 3)
        let sequence = LayerEffect.coalesce([warp, half, noEffect, half])
        XCTAssertEqual(sequence.count, 1)
        let red = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: size))
        let output = try sequence[0].apply(to: red, time: 0.5, canvas: red)
        XCTAssertEqual(Int(pixel(output, 50, 40)[3]), 64, accuracy: 2)
        XCTAssertEqual(LayerEffect.coalesce(Array(repeating: warp, count: 17)).count, 3)
    }

    func testExportedCameraRotationsAndLegacyDegrees() throws {
        for angle in [Double.pi / 2, 90] {
            let layer: Object = ["image": "red.png", "size": "60 10", "angles": "0 0 \(angle)"]
            let doc: Object = ["camera": ["eye": "0 0 1", "up": "0 1 0"],
                               "general": ["orthogonalprojection": ["width": 100, "height": 80]],
                               "objects": [base, layer]]
            let scene = try SceneComposition(archive: SceneArchive(manifestURL: write("scene.json", doc)))
            let output = try scene.frame(at: 0, size: size, pointer: nil)
            XCTAssertEqual(pixel(output, 50, 60), [255, 0, 0, 255])
            XCTAssertEqual(pixel(output, 70, 40), [0, 0, 255, 255])
        }
    }

    func testQuarterBlurKernelSelectorMatchesItsTapCount() throws {
        try requireMetal()
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", [:])))
        // A single opaque texel on the quarter-size grid. The output
        // pixel center falls 1/8 texel to the left of the impulse center.
        let area = CGRect(x: 0, y: 0, width: 64, height: 64)
        let stripe = CIImage(color: .white).cropped(to: CGRect(x: 32, y: 0, width: 4, height: 64))
        let input = stripe.composited(over: CIImage(color: .clear).cropped(to: area))
        func response(_ kernel: Int?) throws -> Int {
            var pass: Object = ["constantshadervalues": ["scale": "1 0"]]
            if let kernel { pass["combos"] = ["KERNEL": kernel] }
            let blur = try CompositionBlur([[:], pass, pass, [:]], bindings: Bindings([:]), resources: resources)
            let image = try blur.apply(input, time: 0, magnification: CGSize(width: 1, height: 1))
            return Int(pixel(image, 33, 32)[3])
        }
        XCTAssertEqual(try response(nil), try response(0))
        for (selector, taps, alpha) in [(0, 13, 43), (1, 7, 54), (2, 3, 120)] {
            XCTAssertEqual(try response(selector), try response(taps))
            XCTAssertEqual(try response(selector), alpha, accuracy: 1)
        }
    }

    func testQuarterBlurReconstructsAtZeroScaleAndCombinesInsideFinalMask() throws {
        try requireMetal()
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", [:])))
        let area = CGRect(x: 0, y: 0, width: 64, height: 64)
        let mask = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 64))
            .composited(over: CIImage(color: .black).cropped(to: area))
        try context.writePNGRepresentation(of: mask, to: directory.appendingPathComponent("matte.png"),
                                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let input = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 64))
            .composited(over: CIImage(color: .blue).cropped(to: area))
        let pass: Object = ["constantshadervalues": ["scale": "0 0"]]
        let output: Object = ["constantshadervalues": ["compositecolor": "1 0 0"],
                              "textures": [NSNull(), "matte.png", NSNull()] as [Any]]
        let blur = try CompositionBlur([[:], pass, pass, output], bindings: Bindings([:]), resources: resources)
        let image = try blur.apply(input, time: 0, magnification: CGSize(width: 1, height: 1))
        XCTAssertEqual(pixel(image, 4, 4), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, 48, 4), [0, 0, 255, 255])
        XCTAssertGreaterThan(pixel(image, 16, 4)[0], 5)
        XCTAssertLessThan(pixel(image, 16, 4)[0], 175)
        for invalid in [["_rt_canvas"], ["", "_rt_canvas"], ["", "../escape.png"]] {
            XCTAssertThrowsError(try CompositionBlur([[:], pass, pass, ["textures": invalid]],
                                                     bindings: Bindings([:]), resources: resources))
        }
    }

    func testQuarterBlurUnderCutoutAndPreservedAlpha() throws {
        try requireMetal()
        let resources = try SceneResources(SceneArchive(manifestURL: write("scene.json", [:])))
        let area = CGRect(x: 0, y: 0, width: 96, height: 64)
        let input = CIImage(color: .white).cropped(to: CGRect(x: 32, y: 16, width: 32, height: 32))
            .composited(over: CIImage(color: .clear).cropped(to: area))
        func draw(_ mode: Int, alpha: Int = 1) throws -> CIImage {
            let out: Object = ["combos": ["COMPOSITE": mode, "BLURALPHA": alpha, "BLENDMODE": 7],
                               "constantshadervalues": ["compositealpha": 0.5]]
            let blur = try CompositionBlur([[:], [:], [:], out], bindings: Bindings([:]), resources: resources)
            return try blur.apply(input, time: 0, magnification: CGSize(width: 1, height: 1))
        }
        XCTAssertEqual(pixel(try draw(0, alpha: 0), 30, 30)[3], 0)
        for mode in [1, 2, 3] {
            let image = try draw(mode)
            XCTAssertEqual(pixel(image, 48, 30)[3], mode == 3 ? 0 : 255)
            XCTAssertGreaterThan(pixel(image, 30, 30)[3], 5)
            XCTAssertLessThan(pixel(image, 30, 30)[3], 128)
        }
        XCTAssertThrowsError(try draw(4))
    }

    func testProceduralShaftsProduceLightOnlyInsideQuad() throws {
        try requireMetal()
        let pass: Object = ["constantshadervalues": ["point0": "0.2 0.2", "point1": "0.8 0.2",
                                                     "point2": "0.8 0.8", "point3": "0.2 0.8"]]
        let effect: Object = ["file": "effects/lightshafts/effect.json", "passes": [pass]]
        let layer: Object = ["shape": "quad", "size": "100 80", "effects": [effect]]
        let scene = try composition([base, layer])
        let output = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertGreaterThan(pixel(output, 50, 40)[0], 30)
        XCTAssertEqual(pixel(output, 5, 40), [0, 0, 255, 255])
        XCTAssertThrowsError(try composition([base, ["shape": "quad"]]))
    }

    func testRadialLightHonorsAngularSectorRadiusAndAdditiveExposure() throws {
        try requireMetal()
        let settings: Object = ["rayradius": 0.22, "rayfeather": "0.01 0.02", "noiseamount": 0,
                                "rayscale": "0 0", "colorastart": "1 0 0", "colorend": "1 0 0",
                                "rayzstartangle": 0.75, "rayzzendangle": 0.25]
        let pass: Object = ["constantshadervalues": settings, "combos": ["DIRECTDRAW": 1, "RAYMODE": 1]]
        let effect: Object = ["file": "effects/lightshafts/effect.json", "passes": [pass]]
        let scene = try composition([base, ["shape": "quad", "effects": [effect]]])
        let output = try scene.frame(at: 0, size: size, pointer: nil)
        // Radius excludes the center of the light. The sector crosses
        // zero turns and lights only the right-hand annulus.
        XCTAssertEqual(pixel(output, 58, 40), [0, 0, 255, 255])
        let lit = pixel(output, 77, 40)
        XCTAssertGreaterThan(lit[0], 30)
        XCTAssertEqual(lit[2], 255)
        XCTAssertEqual(pixel(output, 23, 40), [0, 0, 255, 255])
    }

    func testUnsizedLightQuadUsesTopOriginWithinProjection() throws {
        try requireMetal()
        let pass: Object = ["constantshadervalues": ["point0": "0.1 0.05", "point1": "0.9 0.05",
                                                     "point2": "0.9 0.45", "point3": "0.1 0.45",
                                                     "rayradius": 0.5, "noiseamount": 0] as Object]
        let effect: Object = ["file": "effects/lightshafts/effect.json", "passes": [pass]]
        let scene = try composition([base, ["shape": "quad", "effects": [effect]]])
        let output = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertGreaterThan(pixel(output, 50, 60)[0], 15)
        XCTAssertEqual(pixel(output, 50, 20), [0, 0, 255, 255])
    }

    func testParticleAndEffectLimitsRejectUnsupportedInputs() throws {
        let particle: Object = ["particle": "particle.json"]
        try write("particle.json", ["material": "red.png", "emitter": [["name": "boxrandom", "rate": 257]]])
        XCTAssertThrowsError(try composition([base, particle]))
        try write("particle.json", ["material": "red.png", "emitter": [["name": "boxrandom", "rate": 129]]])
        XCTAssertThrowsError(try composition([base, particle, particle]))
        try write("particle.json", ["material": "red.png", "emitter": [["name": "layerimage"]]])
        XCTAssertThrowsError(try composition([base, particle]))
        XCTAssertThrowsError(try composition([["image": "white.png", "effects": [["file": "effects/custom/effect.json"]]]]))
        let mask: Object = ["file": "effects/tint/effect.json", "passes": [["textures": ["custom"]]]]
        XCTAssertThrowsError(try composition([["image": "white.png", "effects": [mask]]]))
    }

    func testTintOpacityFilterOrderAndBlend() throws {
        let tint: Object = ["file": "effects/tint/effect.json",
                            "passes": [["constantshadervalues": ["color": "1 0 0"]]]]
        let opacity: Object = ["file": "effects/opacity/effect.json", "passes": [
            ["constantshadervalues": ["alpha": ["user": "fade", "value": 0.25]]]
        ]]
        let scene = try composition([base, ["image": "white.png", "effects": [tint, opacity], "blending": "screen"]])
        let mix = pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40)
        XCTAssertEqual(Int(mix[0]), 64, accuracy: 2)
        XCTAssertEqual(mix[1], 0)
        XCTAssertEqual(mix[2], 255)
        try scene.update(properties: ["fade": "1"])
        XCTAssertEqual(pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40), [255, 0, 255, 255])
    }

    func testFisheyeUsesNormalizedDiameterAndTopOrigin() throws {
        try requireMetal()
        let bounds = CGRect(x: 0, y: 0, width: 128, height: 96)
        let source = CIImage(color: .white).cropped(to: CGRect(x: 47, y: 69, width: 6, height: 6))
            .composited(over: CIImage(color: .white).cropped(to: CGRect(x: 29, y: 83, width: 6, height: 6)))
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        let url = try write("scene.json", ["objects": [base]])
        let resources = try SceneResources(SceneArchive(manifestURL: url))
        func render(_ distortion: Double, diameter: Double = 0.5) throws -> CIImage {
            let settings: Object = ["distortion": distortion, "size": diameter, "center": "0.25 0.25"]
            let desc: Object = ["file": "effects/fisheye/effect.json", "passes": [["constantshadervalues": settings]]]
            let layer = try XCTUnwrap(LayerEffect(desc, bindings: Bindings([:]), resources: resources))
            return try layer.apply(to: source, time: 0, canvas: source)
        }
        // The disk is centered on (32, 72) with horizontal and vertical
        // radii of 32 and 24 pixels. The two patches move radially outwards.
        let expanded = try render(1)
        XCTAssertGreaterThan(pixel(expanded, 56, 72)[0], 240)
        XCTAssertGreaterThan(pixel(expanded, 32, 90)[0], 240)
        XCTAssertLessThan(pixel(expanded, 50, 72)[0], 10)
        XCTAssertGreaterThan(pixel(try render(-1), 45, 72)[0], 240)
        XCTAssertEqual(pixel(try render(0), 50, 72), pixel(source, 50, 72))
        XCTAssertEqual(pixel(try render(1, diameter: 0.2), 50, 72), pixel(source, 50, 72))
    }

    func testAllBuiltInFiltersRenderWithFiniteOutput() throws {
        for name in ["blur", "bloom", "brightness", "contrast", "saturation", "hue",
                     "pixelate", "vignette", "scroll", "spin", "shake", "pulse", "waterwave", "motionblur",
                     "radialblur", "sharpen", "fisheye", "pinch", "whirl", "chromaticaberration", "mirror"] {
            let effect: Object = ["file": "effects/\(name)/effect.json"]
            let scene = try composition([base, ["image": "red.png", "effects": [effect]]],
                                        general: ["bloom": true, "bloomstrength": 0.5])
            let frame = try scene.frame(at: 0.125, size: size, pointer: nil)
            XCTAssertEqual(frame.extent, CGRect(origin: .zero, size: size))
            XCTAssertGreaterThan(pixel(frame, 50, 40)[0], 32, name)
        }
    }

    func testSystemFontAliasesUseScenePointUnitsAndPreserveMonospace() throws {
        let url = try write("scene.json", ["objects": [base]])
        let resources = try SceneResources(SceneArchive(manifestURL: url))
        let clock = try resources.font("systemfont_consolas", pointSize: 33, text: nil)
        let sample = NSAttributedString(string: "12:47", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): clock.face
        ])
        let clockLine = CTLineCreateWithAttributedString(sample)
        let width = CTLineGetTypographicBounds(clockLine, nil, nil, nil)
        XCTAssertEqual(width, 5 * SceneGlyphLine.emSize(points: 33) * 1126 / 2048, accuracy: 0.1)
        XCTAssertTrue(CTFontGetSymbolicTraits(clock.face).contains(.traitMonoSpace))
        XCTAssertNil(clock.data)
        let calendar = try resources.font("systemfont_cambria", pointSize: 22, text: "13")
        var digits = Array("13".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: 2)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(calendar.face, &digits, &glyphs, 2))
        var bounds = [CGRect](repeating: .zero, count: 2)
        CTFontGetBoundingRectsForGlyphs(calendar.face, .horizontal, &glyphs, &bounds, 2)
        XCTAssertEqual(bounds[0].minY, bounds[1].minY, accuracy: 3)
        let label = try resources.font("systemfont_arial", pointSize: 12, text: "Label")
        XCTAssertEqual(CTFontGetSize(label.face), 50, accuracy: 0.01)
        let raw = try resources.font("Helvetica", pointSize: 12, text: "Label")
        XCTAssertEqual(CTFontGetSize(raw.face), 12, accuracy: 0.01)
    }

    func testCenteredSystemFontUsesTheSceneLabelBaseline() throws {
        let url = try write("scene.json", ["objects": [base]])
        let resources = try SceneResources(SceneArchive(manifestURL: url))
        let font = try resources.font("systemfont_arial", pointSize: 22, text: "RIVER")
        let sample = NSAttributedString(string: "RIVER", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font.face
        ])
        let line = CTLineCreateWithAttributedString(sample)
        let label = try XCTUnwrap(SceneGlyphLine(line, text: "RIVER", font: font.face, alignment: "center"))
        let material = try Material.text(
            ["text": "RIVER", "font": "systemfont_arial", "pointsize": 22, "verticalalign": "center"],
            bindings: Bindings([:]), resources: resources, hidden: true
        )
        let image = try XCTUnwrap(material.caption).image()
        XCTAssertEqual(image.extent.size, label.size)
    }

    func testSceneGlyphsUsePointUnitsKerningAndTheLastVisibleEdge() throws {
        XCTAssertEqual(SceneGlyphLine.emSize(points: 60), 250, accuracy: 0.00001)
        XCTAssertEqual(SceneGlyphLine.emSize(points: 18.4), 18.390625 * 300 / 72, accuracy: 0.00001)
        let font = CTFontCreateWithName("Helvetica" as CFString, 100, nil)
        func label(_ text: String, _ alignment: String) -> SceneGlyphLine? {
            let attrs = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            let run = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            return SceneGlyphLine(run, text: text, font: font, alignment: alignment)
        }
        let left = try XCTUnwrap(label("AV 90°", "left"))
        XCTAssertEqual(left.positions[0].x, 0)
        XCTAssertTrue(left.positions.allSatisfy { $0.x == floor($0.x) && $0.y == floor($0.y) })
        XCTAssertLessThan(left.positions[1].x, try XCTUnwrap(label("AA", "left")).positions[1].x)
        let center = try XCTUnwrap(label("AV 90°", "center"))
        XCTAssertGreaterThan(center.size.width, 0)
        XCTAssertNil(label("安全", "center"))
        XCTAssertNil(label("two\nlines", "center"))
    }

    func testHiddenEditorNoteDefersRasterAndStillChecksVisibilityEdits() throws {
        let note: Object = [
            "text": String(repeating: "W", count: 256), "pointsize": 128,
            "visible": ["user": "show", "value": false]
        ]
        let scene = try composition([base, note])
        let original = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertThrowsError(try scene.update(properties: ["show": "1"]))
        XCTAssertEqual(pixel(original, 50, 40), pixel(try scene.frame(at: 1, size: size, pointer: nil), 50, 40))
        XCTAssertThrowsError(try composition([base, ["text": String(repeating: "a", count: 4097),
                                                     "visible": false]]))
    }

    func testFixedPitchCaptionUsesWholePixelColumns() throws {
        let font = try XCTUnwrap(CTFontCreateUIFontForLanguage(.userFixedPitch, 12.5, nil))
        var zero: UniChar = 48, glyph: CGGlyph = 0
        XCTAssertTrue(CTFontGetGlyphsForCharacters(font, &zero, &glyph, 1))
        let cell = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
        let line = String(repeating: "0", count: 48)
        let track = try Bindings([:]).textTrack(line + "\n" + line)
        // Multiline captions use the installed face for drawing. The data
        // marks it as a packaged scene font without loading another file.
        let caption = try SceneCaption(track, font: font, fontData: Data())
        let image = try caption.image()
        XCTAssertEqual(image.extent.width, floor(cell) * 48, accuracy: 1)
        let ordinary = try SceneCaption(track, font: font)
        XCTAssertEqual(try ordinary.image().extent.width, ceil(cell * 48), accuracy: 1)
    }

    func testMultilineCaptionGrowsAwayFromItsVerticalAnchor() throws {
        func render(_ vertical: String, alignment: String? = nil) throws -> [UInt8] {
            var label: Object = ["text": "H\nH", "pointsize": 12, "origin": "50 40 0",
                                 "verticalalign": vertical, "horizontalalign": "right"]
            if let alignment { label["alignment"] = alignment }
            let scene = try composition([base, label])
            let image = try scene.frame(at: 0, size: size, pointer: nil)
            var bytes = [UInt8](repeating: 0, count: 100 * 80 * 4)
            context.render(image, toBitmap: &bytes, rowBytes: 400, bounds: image.extent, format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let top = try render("top"), bottom = try render("bottom")
        XCTAssertFalse(top == bottom)
        XCTAssertTrue(try render("bottom", alignment: "topright") == top)
        XCTAssertTrue(try render("top", alignment: "bottomright") == bottom)
    }

    func testPointSizeChangesGlyphBoundsAndClearingTextRemovesGlyphs() throws {
        let scene = try composition([base, ["text": ["user": "label", "value": "M"],
                                            "pointsize": ["user": "pt", "value": 12], "size": "60 50"]])
        func ink() throws -> Int {
            let image = try scene.frame(at: 0, size: size, pointer: nil)
            var bytes = [UInt8](repeating: 0, count: 100 * 80 * 4)
            context.render(image, toBitmap: &bytes, rowBytes: 400, bounds: image.extent, format: .RGBA8, colorSpace: nil)
            return stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0] > 128 }.count
        }
        let small = try ink()
        XCTAssertGreaterThan(small, 0)
        try scene.update(properties: ["pt": "36"])
        XCTAssertGreaterThan(try ink(), small * 3)
        try scene.update(properties: ["label": ""])
        XCTAssertEqual(try ink(), 0)
        for name in ["fonts/../font.ttf", "/fonts/font.ttf", "materials/font.ttf", "fonts/font.json"] {
            XCTAssertThrowsError(try composition([base, ["text": "M", "font": name]])) {
                XCTAssertEqual($0 as? SceneInputError, .unsafePath)
            }
        }
    }

    func testDisabledHDRDoesNotBlackOutTextWithSavedZeroGain() throws {
        let text: Object = ["text": "SW", "pointsize": 28, "brightness": 0]
        func peak(_ hdr: Bool) throws -> UInt8 {
            let scene = try composition([base, text], general: ["hdr": hdr, "bloom": false])
            let image = try scene.frame(at: 0, size: size, pointer: nil)
            var result = [UInt8](repeating: 0, count: 100 * 80 * 4)
            context.render(image, toBitmap: &result, rowBytes: 400, bounds: image.extent, format: .RGBA8, colorSpace: nil)
            return stride(from: 0, to: result.count, by: 4).map { result[$0] }.max() ?? 0
        }
        XCTAssertGreaterThan(try peak(false), 200)
        XCTAssertEqual(try peak(true), 0)
    }

    func testTextUsesRealGlyphsAndLivePropertyValue() throws {
        let scene = try composition([base, ["text": ["user": "word", "value": "O"], "pointsize": 28]])
        func pixels(_ image: CIImage) -> [UInt8] {
            var result = [UInt8](repeating: 0, count: 100 * 80 * 4)
            context.render(image, toBitmap: &result, rowBytes: 400, bounds: image.extent, format: .RGBA8, colorSpace: nil)
            return result
        }
        let initial = pixels(try scene.frame(at: 0, size: size, pointer: nil))
        XCTAssertTrue(stride(from: 0, to: initial.count, by: 4).contains(where: { initial[$0] > 200 }))
        try scene.update(properties: ["word": "K"])
        XCTAssertNotEqual(initial, pixels(try scene.frame(at: 0, size: size, pointer: nil)))
    }
}

extension SceneDrawingTests {
    private func meshFixture() throws {
        try """
        v -12 -12 0
        v 12 -12 0
        v 12 12 0
        v -12 12 0
        vt 0 0
        vt 1 0
        vt 1 1
        vt 0 1
        f -4/1 -3/2 -2/3 -1/4
        """.write(to: directory.appendingPathComponent("quad.obj"), atomically: true, encoding: .utf8)
    }

    func testOBJGeometryAndIndexBounds() throws {
        try meshFixture()
        let mesh = try SceneMesh(obj: Data(contentsOf: directory.appendingPathComponent("quad.obj")))
        XCTAssertEqual(mesh.vertices.count, 6)
        XCTAssertEqual(mesh.vertices[0].normal.z, 1)
        XCTAssertEqual(mesh.vertices[2].uv.x, 1)
        XCTAssertEqual(mesh.size.x, 24)
        let triangle = "v 0 0 0\nv 0 1 0\nv 1 0 0\n"
        for invalid in ["f 1 2 0", "f 1 -4 3", "f 1 2 4", "f 1 1 1", "f 1 2 3\nmtllib ../external.mtl"] {
            XCTAssertThrowsError(try SceneMesh(obj: Data((triangle + invalid).utf8)))
        }
        let inline: Object = ["vertices": [0,0,0,0,0,1,0,0, 1,0,0,0,0,1,1,0, 0,1,0,0,0,1,0,1], "indices": [0,1,2]]
        XCTAssertEqual(try SceneMesh(inline: inline).vertices.count, 3)
        XCTAssertThrowsError(try SceneMesh(inline: ["vertices": inline["vertices"]!, "indices": [0, 1, 3]]))
    }

    func testMeshDepthAndCoordinateSystem() throws {
        try requireMeshOutput()
        try meshFixture()
        let near: Object = ["model": "quad.obj", "origin": "35 20 10", "color": "1 0 0"]
        let far: Object = ["model": "quad.obj", "origin": "45 20 0", "color": "0 1 0"]
        let scene = try composition([base, near, far])
        let frame = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(pixel(frame, 40, 20), [255, 0, 0, 255])
        XCTAssertEqual(pixel(frame, 53, 20), [0, 255, 0, 255])
        XCTAssertEqual(pixel(frame, 40, 60), [0, 0, 255, 255])
    }

    func testPerspectiveChangesProjectedCoverage() throws {
        try requireMeshOutput()
        try meshFixture()
        let model: Object = ["model": "quad.obj", "origin": "50 40 35", "color": "1 0 0", "perspective": true]
        let frame = try composition([base, model]).frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(pixel(frame, 70, 40), [255, 0, 0, 255])
        XCTAssertEqual(pixel(frame, 80, 40), [0, 0, 255, 255])
    }

    func testDirectionalPointAndSpotLightFalloff() throws {
        try requireMeshOutput()
        let surface: Object = ["image": "white.png", "size": "100 80", "lighting": true]
        for kind in ["directional", "point", "spot"] {
            let light: Object = ["light": kind, "origin": "50 40 10", "color": "1 0 0", "intensity": 1,
                                 "radius": 60, "angle": 60]
            let graph = try composition([surface, light], general: ["ambientcolor": "0 0 0"])
            let frame = try graph.frame(at: 0, size: size, pointer: nil)
            XCTAssertGreaterThan(pixel(frame, 50, 40)[0], 160, kind)
            XCTAssertEqual(pixel(frame, 50, 40)[1], 0, kind)
            let edge = pixel(frame, 65, 40)[0]
            switch kind {
            case "directional": XCTAssertGreaterThan(edge, 240)
            case "spot": XCTAssertEqual(edge, 0)
            default: XCTAssertTrue((20...140).contains(edge), "Point light value \(edge)")
            }
        }
    }

    func testHDRReinhardAndBloomHalo() throws {
        let object: Object = ["image": "white.png", "size": "12 12", "brightness": 4]
        let noGlow = try composition([object], general: ["bloomhdr": true, "bloom": false])
        let compressed = try noGlow.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(Int(pixel(compressed, 50, 40)[0]), 204, accuracy: 3)
        XCTAssertEqual(pixel(compressed, 59, 40)[0], 0)
        let glow = try composition([object], general: ["bloomhdr": true, "bloomhdrthreshold": 1,
                                     "bloomhdrstrength": 2, "bloomtint": "0 1 0"])
        let frame = try glow.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(Int(pixel(frame, 50, 40)[0]), 204, accuracy: 3)
        XCTAssertGreaterThan(pixel(frame, 50, 40)[1], 204)
        XCTAssertGreaterThan(pixel(frame, 59, 40)[1], 10)
        XCTAssertEqual(pixel(frame, 59, 40)[0], 0)
    }

    private func requireMetal() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal-only pixel check") }
    }
}

extension SceneDrawingTests {
    func testBoundedFragmentPlanRejectsUnsupportedCode() throws {
        let bindings = try Bindings([:])
        let legal = "void main(){vec4 c = texture2D(g_Texture0,v_TexCoord.xy); gl_FragColor = c.bgra;}"
        let plan = try FragmentPlan(legal, parameters: [:], bindings: bindings)
        XCTAssertEqual(plan.requiredTextures, [0])
        XCTAssertTrue(plan.isStatic)
        for invalid in ["#include \"other\"\n" + legal, "void main(){while(true){} }",
                        "void main(){gl_FragColor = texture2D(g_Texture4,v_TexCoord);}",
                        "void main(){gl_FragColor = vec4(" + String(repeating: "1+", count: 40) + "1);}"] {
            XCTAssertThrowsError(try FragmentPlan(invalid, parameters: [:], bindings: bindings))
        }
    }

    func testCustomColorProgramFramebufferAndTime() throws {
        try requireMetal()
        let shaders = directory.appendingPathComponent("shaders")
        try FileManager.default.createDirectory(at: shaders, withIntermediateDirectories: false)
        let fragment = """
        uniform sampler2D g_Texture0;
        uniform sampler2D g_Texture1;
        uniform float g_Time;
        uniform float g_Strength;
        varying vec2 v_TexCoord;
        void main() {
            vec4 a = texSample2D(g_Texture0, v_TexCoord);
            vec4 b = texSample2D(g_Texture1, v_TexCoord);
            float phase = sin(g_Time) * g_Strength;
            gl_FragColor = vec4(mix(a.rgb, b.rgb, phase), a.a);
        }
        """
        try fragment.write(to: shaders.appendingPathComponent("mix.frag"), atomically: true, encoding: .utf8)
        try "void main(){gl_FragColor=texture(g_Texture0,v_TexCoord).bgra;}"
            .write(to: shaders.appendingPathComponent("swap.frag"), atomically: true, encoding: .utf8)
        let first: Object = ["shader": "mix", "textures": ["red.png", "_rt_FullFrameBuffer"],
                             "constantshadervalues": ["strength": ["user": "mix", "value": 1]]]
        let second: Object = ["shader": "swap", "textures": [NSNull()]]
        try write("mixed.json", ["passes": [first, second]])
        let scene = try composition([base, ["image": "mixed.json", "size": "100 80"]])
        XCTAssertFalse(scene.isStatic)
        XCTAssertEqual(pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40), [0, 0, 255, 255])
        XCTAssertEqual(pixel(try scene.frame(at: .pi/2, size: size, pointer: nil), 50, 40), [255, 0, 0, 255])
        try scene.update(properties: ["mix": "0.5"])
        let mixed = pixel(try scene.frame(at: .pi/2, size: size, pointer: nil), 50, 40)
        XCTAssertEqual(Int(mixed[0]), 128, accuracy: 2)
        XCTAssertEqual(Int(mixed[2]), 128, accuracy: 2)
    }

    func testDirectionalDepthMapShadowsElevatedReceiverAndOnlyAffectsDirectLight() throws {
        try requireMeshOutput()
        try meshFixture()
        let receiver: Object = ["model": "quad.obj", "origin": "50 40 5", "size": "90 70", "lighting": true,
                                "castshadow": false, "color": "1 1 1"]
        let caster: Object = ["model": "quad.obj", "origin": "65 40 25", "lighting": false, "color": "1 0 0"]
        let sun: Object = ["light": "directional", "angles": "0 45 0", "castshadow": true,
                           "shadowstrength": 1, "color": "1 0 0"]
        let fill: Object = ["light": "directional", "color": "0 1 0"]
        func render(_ model: Object, shadows: Bool = true, selfShadow: Bool = false) throws -> CIImage {
            var plane = receiver
            plane["castshadow"] = selfShadow
            let general: Object = ["orthogonalprojection": ["width": 100, "height": 80], "ambientcolor": "0.1 0.1 0.1"]
            let url = try write("scene.json", ["general": general, "objects": [plane, model, sun, fill]])
            return try SceneComposition(archive: SceneArchive(manifestURL: url), shadows: shadows)
                .frame(at: 0, size: size, pointer: nil)
        }
        let shadowed = try render(caster)
        let clear = try render(caster, shadows: false)
        let a = pixel(shadowed, 45, 40), b = pixel(clear, 45, 40)
        XCTAssertLessThan(Int(a[0]) + 60, Int(b[0]))
        XCTAssertGreaterThan(a[0], 0)
        XCTAssertEqual(a[1], b[1])
        XCTAssertEqual(a[2], b[2])
        XCTAssertEqual(pixel(shadowed, 20, 40), pixel(clear, 20, 40))
        // A receiver five units above the backdrop shifts the shadow
        // rightward five pixels compared to projection onto z = 0.
        XCTAssertEqual(pixel(shadowed, 30, 40), pixel(clear, 30, 40))
        var off = caster
        off["castshadow"] = false
        XCTAssertEqual(pixel(try render(off), 45, 40), b)
        let both = try render(caster, selfShadow: true)
        XCTAssertEqual(pixel(both, 20, 40), pixel(clear, 20, 40))
        XCTAssertLessThan(Int(pixel(both, 45, 40)[0]) + 60, Int(b[0]))
    }

    func testProjectedShadowObeysSpotConeRadiusAndDisabledLight() throws {
        try requireMeshOutput()
        try meshFixture()
        let caster: Object = ["model": "quad.obj", "origin": "50 40 20", "lighting": false]
        var lamp: Object = ["light": "spot", "origin": "90 40 60", "angles": "0 45 0",
                           "innercone": 8, "outercone": 15, "radius": 300, "castshadow": true, "shadowstrength": 1]
        func blue(_ light: Object) throws -> UInt8 {
            let image = try composition([base, caster, light]).frame(at: 0, size: size, pointer: nil)
            return pixel(image, 30, 40)[2]
        }
        XCTAssertLessThan(try blue(lamp), 220)
        lamp["angles"] = "0 0 0"
        XCTAssertEqual(try blue(lamp), 255)
        lamp["light"] = "point"
        lamp["radius"] = 50
        XCTAssertEqual(try blue(lamp), 255)
        lamp["radius"] = 300
        lamp["intensity"] = 0
        XCTAssertEqual(try blue(lamp), 255)
    }

    func testQualitySwitchesAffectShadowReflectionVolumeAndBloomPixels() throws {
        try requireMeshOutput()
        try meshFixture()
        let model: Object = ["model": "quad.obj", "origin": "50 40 20", "color": "1 0 0",
                             "reflectionstrength": 1, "lighting": false]
        let light: Object = ["light": "directional", "angles": "0 45 0", "castshadows": true]
        let projection = ["orthogonalprojection": ["width": 100, "height": 80]]
        let path = try write("scene.json", ["general": projection, "objects": [base, model, light]])
        func render(_ shadows: Bool = true, _ reflections: Bool = true,
                    _ volume: Bool = true, _ post: Bool = true) throws -> CIImage {
            let scene = try SceneComposition(archive: SceneArchive(manifestURL: path), postProcessing: post,
                                             shadows: shadows, reflections: reflections, volumetrics: volume)
            return try scene.frame(at: 0, size: size, pointer: nil)
        }
        let all = try render()
        let plain = try render(false, false)
        XCTAssertLessThan(pixel(all, 30, 40)[2], 180)
        XCTAssertEqual(pixel(plain, 30, 40)[2], 255)
        XCTAssertGreaterThan(pixel(all, 50, 40)[2], 140)
        XCTAssertEqual(pixel(plain, 50, 40), [255, 0, 0, 255])
        let point: Object = ["light": "point", "origin": "50 40 30", "radius": 40,
                             "volumetricstrength": 1, "color": "1 0 0"]
        let surface: Object = ["image": "blue.png", "size": "100 80", "lighting": true]
        try write("scene.json", ["general": projection, "objects": [surface, point]])
        XCTAssertGreaterThan(pixel(try render(), 50, 40)[0], pixel(try render(true, true, false), 50, 40)[0] + 50)
        let hdr: Object = ["bloomhdr": true, "bloom": false, "orthogonalprojection": ["width": 100, "height": 80]]
        try write("scene.json", ["general": hdr, "objects": [base]])
        XCTAssertLessThan(pixel(try render(), 50, 40)[2], pixel(try render(true, true, true, false), 50, 40)[2])
    }

    func testMultipleEmittersAndLifetimeColorTransition() throws {
        let emitters: [Object] = ["-20 0 0", "20 0 0"].map {
            ["name": "boxrandom", "offset": $0, "instantaneous": 1, "rate": 0]
        }
        let spec: Object = ["material": "white.png", "emitter": emitters,
                            "initializer": [["name": "lifetimerandom", "min": 2]],
                            "operator": [["name": "colorchange", "startvalue": "1 0 0", "endvalue": "0 1 0"]]]
        try write("dual.json", spec)
        let scene = try composition([base, ["particle": "dual.json"]])
        let frame = try scene.frame(at: 1, size: size, pointer: nil)
        for x in [30, 70] {
            let color = pixel(frame, x, 40)
            XCTAssertEqual(Int(color[0]), 128, accuracy: 2)
            XCTAssertEqual(Int(color[1]), 128, accuracy: 2)
            XCTAssertEqual(color[2], 0)
        }
    }
}

extension SceneDrawingTests {
    func testExternalEffectMaterialAndVisibleOverride() throws {
        try requireMetal()
        for subdirectory in ["effects/invert", "shaders"] {
            try FileManager.default.createDirectory(at: directory.appendingPathComponent(subdirectory),
                                                    withIntermediateDirectories: true)
        }
        try """
        uniform float g_Amount;
        void main() {
            vec4 color = texSample2D(g_Texture0, v_TexCoord.xy);
            color.rgb = mix(color.rgb, vec3(1.0) - color.rgb, g_Amount);
            gl_FragColor = color;
        }
        """.write(to: directory.appendingPathComponent("shaders/invert.frag"), atomically: true, encoding: .utf8)
        try write("effects/invert/effect.json", ["passes": [["material": "invert.json"]]])
        try write("invert.json", ["passes": [["shader": "invert", "constantshadervalues": ["amount": 0]]]])
        let effect: Object = ["file": "effects/invert/effect.json", "visible": ["user": "on", "value": true],
                              "passes": [["constantshadervalues": ["amount": 1]]]]
        let scene = try composition([["image": "red.png", "effects": [effect]]])
        XCTAssertEqual(pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40), [0, 255, 255, 255])
        try scene.update(properties: ["on": "false"])
        XCTAssertEqual(pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40), [255, 0, 0, 255])
    }

    func testEmissiveMapLightsUnlitPixels() throws {
        try requireMeshOutput()
        let pass: Object = ["shader": "generic2", "textures": ["red.png", NSNull(), "blue.png"],
                            "constantshadervalues": ["emissivebrightness": 1]]
        try write("surface.json", ["passes": [pass]])
        let scene = try composition([["image": "surface.json"]], general: ["ambientcolor": "0 0 0"])
        XCTAssertEqual(pixel(try scene.frame(at: 0, size: size, pointer: nil), 50, 40), [0, 0, 255, 255])
    }
}
