// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneImageMaterialTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let size = CGSize(width: 24, height: 24)
    private var context: CIContext!

    override func setUpWithError() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        context = CIContext(mtlDevice: device)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let colors: [String: CIColor] = ["white": .white, "black": .black, "red": .red,
                                        "blue": .blue, "clear": .clear,
                                        "side": CIColor(red: 1, green: 0.5, blue: 0.5)]
        for (name, color) in colors {
            let rect = CGRect(origin: .zero, size: size)
            let destination = directory.appendingPathComponent(name + ".png")
            let image = CIImage(color: color).cropped(to: rect)
            try context.writePNGRepresentation(of: image, to: destination, format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        }
        let rect = CGRect(origin: .zero, size: size)
        let left = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 12, height: 24))
        let split = left.composited(over: CIImage(color: .blue).cropped(to: rect))
        try context.writePNGRepresentation(of: split, to: directory.appendingPathComponent("split.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
    }

    override func tearDownWithError() throws {
        if context != nil { try FileManager.default.removeItem(at: directory) }
        context = nil
    }

    private func scene(_ shader: String, maps: [Any], flags: Object, parameters: Object,
                       lights: [Object] = [], reflections: Bool = true, effects: [Object] = [],
                       ambient: String = "0 0 0", layerAlpha: Double = 1, origin: String? = nil) throws -> SceneComposition {
        let material = directory.appendingPathComponent("surface.json")
        let pass: Object = ["shader": shader, "textures": maps, "combos": flags,
                            "blending": "translucent", "constantshadervalues": parameters]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]]).write(to: material)
        let general: Object = ["orthogonalprojection": ["width": 24, "height": 24],
                               "ambientcolor": ambient, "clearcolor": "0 1 0"]
        var layer: Object = ["image": "surface.json", "size": "24 24", "effects": effects, "alpha": layerAlpha]
        layer["origin"] = origin
        let scene: Object = ["objects": [layer] + lights, "general": general]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: url)
        return try SceneComposition(archive: SceneArchive(manifestURL: url), reflections: reflections)
    }

    private func pixel(_ scene: SceneComposition, at time: Double = 0, x: CGFloat = 12, y: CGFloat = 12) throws -> [UInt8] {
        let image = try scene.frame(at: time, size: size, pointer: nil)
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return bytes
    }

    func testCoastalMotionUsesAuthoredCanvasAtReducedResolution() throws {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 96)
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 96))
        let split = red.composited(over: CIImage(color: .blue).cropped(to: rect))
        let clear = CIImage(color: .clear).cropped(to: rect)
        let mask = CIImage(color: .white).cropped(to: rect)
        let motion = try ImageMotion(.cloud, settings: ["speed": 0.25, "amount": 1],
                                     bindings: Bindings([:]), base: Texture(split))
        let renderer = try ImageMotionPass()
        func sample(_ time: Double, mask: CIImage) throws -> [UInt8] {
            let image = try renderer.apply(motion, time: time, input: split, sources: [1: mask])
            var bytes = [UInt8](repeating: 0, count: 16)
            context.render(image, toBitmap: &bytes, rowBytes: 16,
                           bounds: CGRect(x: 158, y: 48, width: 4, height: 1), format: .RGBA8, colorSpace: nil)
            return bytes
        }
        XCTAssertNotEqual(try sample(0, mask: mask), try sample(2, mask: mask))
        XCTAssertEqual(try sample(0, mask: clear), try sample(2, mask: clear))
        XCTAssertThrowsError(try scene("effects/cloud", maps: ["split", "white"], flags: [:], parameters: [:]))
    }

    func testCoastalRainUsesLayerCoordinatesAndWraps() throws {
        func alpha(_ phase: Double) throws -> UInt8 {
            let image = try CoastalMaterial.droplets(phase: phase)
            XCTAssertEqual(image.extent, CGRect(x: 0, y: 0, width: 418, height: 536))
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: 330, y: 286, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            return pixel[3]
        }
        XCTAssertEqual(try alpha(0), 0)
        XCTAssertGreaterThan(try alpha(0.069), 100)
        XCTAssertEqual(try alpha(0.069), try alpha(1.069))
        XCTAssertEqual(try alpha(0.08), 0)
    }

    func testCoastalAtlasAndEyePreserveTheirLocalBounds() throws {
        let base = CGRect(x: 0, y: 0, width: 312, height: 144)
        let white = CIImage(color: .white).cropped(to: base)
        let iris = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 300, height: 270))
        let lid = CIImage(color: .clear).cropped(to: base)
        let eye = try CoastalMaterial.eye([white, iris, iris, iris, lid])
        XCTAssertEqual(eye.extent, base)
        XCTAssertThrowsError(try CoastalMaterial.eye([white, white, iris, iris, lid]))
        let atlas = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1344, height: 240))
        XCTAssertEqual(CoastalMaterial.clock(atlas, fraction: 0.5).extent, CGRect(x: 0, y: 0, width: 362, height: 168))
    }

    func testInstancedImageUsesItsOwnLocalArtworkWhenMediaIsUnavailable() throws {
        let pass: Object = ["shader": "genericimage2", "textures": ["white.png"], "combos": ["version": 2]]
        let material: Object = ["passes": [pass]]
        let descriptor: Object = ["instanced": true, "solidlayer": true, "material": "shared.json"]
        try JSONSerialization.data(withJSONObject: material).write(to: directory.appendingPathComponent("shared.json"))
        try JSONSerialization.data(withJSONObject: descriptor).write(to: directory.appendingPathComponent("model.json"))
        func load(_ overrides: [Any]) throws -> SceneComposition {
            let thumbnail = ["type": "system", "name": "$mediaThumbnail"]
            let instance: Object = ["textures": overrides, "usertextures": [thumbnail]]
            let first: Object = ["image": "model.json", "size": "12 24", "origin": "6 12", "instance": instance]
            let second: Object = ["image": "model.json", "size": "12 24", "origin": "18 12",
                                  "instance": ["textures": [NSNull()]]]
            let general: Object = ["orthogonalprojection": ["width": 24, "height": 24]]
            let url = directory.appendingPathComponent("scene.json")
            try JSONSerialization.data(withJSONObject: ["objects": [first, second], "general": general]).write(to: url)
            return try SceneComposition(archive: SceneArchive(manifestURL: url))
        }
        let scene = try load(["red.png"])
        XCTAssertEqual(try pixel(scene, x: 6), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(scene, x: 18), [255, 255, 255, 255])
        XCTAssertThrowsError(try load(["../outside.png"]))
        XCTAssertThrowsError(try load(Array(repeating: "red.png", count: 17)))
        XCTAssertThrowsError(try load([true]))
    }

    func testGenericImage4EmissiveColorMaskAndTimeline() throws {
        try requireMeshOutput()
        let timeline: Object = ["mode": "single", "fps": 1, "keyframes": [
            ["frame": 0, "value": 0], ["frame": 1, "value": 1]]]
        let parameters: Object = ["emissiveColor": "1 0 0", "emissiveBrightness": ["animation": timeline, "value": 0]]
        func load(_ name: String) throws -> SceneComposition {
            try scene("genericimage4", maps: ["white.png", NSNull(), name], flags: ["lighting": 1],
                      parameters: parameters)
        }
        let visible = try load("black.png")
        XCTAssertFalse(visible.isStatic)
        XCTAssertEqual(try pixel(visible), [0, 0, 0, 255])
        XCTAssertEqual(try pixel(visible, at: 1), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(load("clear.png"), at: 1), [0, 0, 0, 255])
    }

    func testLitImageDefaultsEmissionOnlyWithPackedMask() throws {
        try requireMeshOutput()
        func color(_ maps: [Any], _ parameters: Object = [:]) throws -> [UInt8] {
            try pixel(scene("genericimage4", maps: maps, flags: ["LIGHTING": 1], parameters: parameters))
        }
        let packed: [Any] = ["red.png", NSNull(), "black.png"]
        XCTAssertEqual(try color(packed), [255, 0, 0, 255])
        XCTAssertEqual(try color(packed, ["emissivebrightness": 0]), [0, 0, 0, 255])
        XCTAssertEqual(try color(["red.png", NSNull(), "clear.png"]), [0, 0, 0, 255])
        XCTAssertEqual(try color(["red.png"]), [0, 0, 0, 255])
    }

    func testLitShineSeesCombinedMaterialAndLayerOpacityOnce() throws {
        try requireMeshOutput()
        func sample(_ threshold: Double?, visible: Bool = true) throws -> [UInt8] {
            var effects: [Object] = []
            if let threshold {
                let gate: Object = ["constantshadervalues": ["raythreshold": threshold, "noiseamount": 0]]
                let cast: Object = ["constantshadervalues": ["rayintensity": 1, "raylength": 0]]
                effects = [["file": "effects/shine/effect.json", "visible": visible,
                            "passes": [gate, cast, [:], [:], [:]]]]
            }
            return try pixel(scene("genericimage4", maps: ["white.png", NSNull(), "black.png"],
                                   flags: ["LIGHTING": 1], parameters: ["alpha": 0.5],
                                   effects: effects, layerAlpha: 0.5))
        }
        // Both half-opacity controls must precede the threshold. A closed
        // gate leaves the quarter-opacity artwork unchanged.
        let plain = try sample(nil)
        XCTAssertEqual(try sample(0.35), plain)
        XCTAssertEqual(try sample(0, visible: false), plain)
        XCTAssertGreaterThan(try sample(0.1)[0], plain[0])
    }

    func testRayThresholdsUsePointLitImageBeforeCasting() throws {
        try requireMeshOutput()
        let color = CIColor(red: 49.0 / 255, green: 49.0 / 255, blue: 49.0 / 255)
        let art = CIImage(color: color).cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: art, to: directory.appendingPathComponent("gray.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let point: Object = ["light": "lpoint", "origin": "12 12 10.575", "radius": 31.25, "intensity": 6.83]
        func surface(_ effects: [Object]) throws -> SceneComposition {
            try scene("genericimage4", maps: ["gray.png"], flags: ["LIGHTING": 1, "REFLECTION": 1],
                      parameters: [:], lights: [point], effects: effects, ambient: "0.3 0.3 0.3")
        }
        let plain = try surface([])
        let center = try pixel(plain), edge = try pixel(plain, x: 1)
        // A uniform 49-gray panel falls on opposite sides of the gate
        // after illumination. Only red receives the extracted highlight.
        for name in ["shine", "godrays"] {
            let gate: Object = ["constantshadervalues": ["raythreshold": 0.23, "noiseamount": 0]]
            let cast: Object = ["constantshadervalues": ["color": "1 0 0", "raylength": 0,
                                                         "rayintensity": name == "shine" ? 0.1375 : 0.55]]
            let blur: Object = ["constantshadervalues": ["blurscale": "0 0"]]
            let image = try surface([["file": "effects/\(name)/effect.json", "passes": [gate, cast, blur, blur, [:]]]])
            let result = try pixel(image)
            XCTAssertGreaterThan(Int(result[0]), Int(center[0]) + 20, name)
            XCTAssertEqual(Int(result[1]), Int(center[1]), accuracy: 2, name)
            XCTAssertEqual(Int(try pixel(image, x: 1)[0]), Int(edge[0]), accuracy: 2, name)
        }
    }

    func testPackedEmissionCompetesWithDirectLightAndPreservesAmbient() throws {
        try requireMeshOutput()
        func sample(_ emission: Double, lit: Bool, ambient: String = "0.15 0.15 0.15") throws -> Int {
            let lights: [Object] = lit ? [["light": "directional", "intensity": 1]] : []
            let material = try scene("genericimage4", maps: ["white.png", NSNull(), "black.png"],
                                     flags: ["LIGHTING": 1], parameters: ["emissivebrightness": emission],
                                     lights: lights, ambient: ambient)
            return Int(try pixel(material)[0])
        }
        let direct = try sample(0, lit: true)
        let glow = try sample(0.6, lit: false)
        XCTAssertGreaterThan(direct, try sample(0.1, lit: false))
        XCTAssertGreaterThan(glow, direct)
        XCTAssertGreaterThan(glow, try sample(0.6, lit: false, ambient: "0 0 0"))
        XCTAssertEqual(try sample(0.1, lit: true), direct, accuracy: 1)
        XCTAssertEqual(try sample(0.6, lit: true), glow, accuracy: 1)
    }

    func testVHSZeroStrengthAndSeparatedChannelsPreserveCoverage() throws {
        try requireMeshOutput()
        let url = directory.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: url)
        // A fixed noise map makes the dropout and channel positions repeatable.
        let gray = CGFloat(128) / 255
        let noise = CIImage(color: CIColor(red: gray, green: gray, blue: gray))
            .cropped(to: CGRect(origin: .zero, size: size))
        let display = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        try context.writePNGRepresentation(of: noise, to: directory.appendingPathComponent("gray.png"),
                                           format: .RGBA8, colorSpace: display)
        let resources = SceneResources(try SceneArchive(manifestURL: url))
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 24)
        let right = CIImage(color: .white).cropped(to: CGRect(x: 640, y: 0, width: 640, height: 24))
        let source = right.composited(over: CIImage(color: .clear).cropped(to: bounds))
        func render(_ strength: Double) throws -> CIImage {
            let pass: Object = ["textures": [NSNull(), "gray.png"],
                                "constantshadervalues": ["strength": strength, "chromatic": 1,
                                                        "distortionstrength": 0, "tracking": 0, "artifacts": 0]]
            let effect = try SurfaceEffect(kind: .vhs, passes: [pass], bindings: Bindings([:]), resources: resources)
            return try effect.apply(to: source, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
        }
        func sample(_ result: CIImage, x: Int) -> [UInt8] {
            var rgba = [UInt8](repeating: 0, count: 4)
            context.render(result, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: x, y: 12, width: 1, height: 1),
                           format: .RGBA8, colorSpace: display)
            return rgba
        }
        let plain = try render(0), separated = try render(1)
        XCTAssertEqual(sample(plain, x: 640), [255, 255, 255, 255])
        XCTAssertEqual(sample(plain, x: 639), [0, 0, 0, 0])
        // On a 1280-pixel desktop the primary sample moves the edge by
        // 8.13 pixels. Its coverage also gates the other two channels.
        XCTAssertEqual(sample(separated, x: 630), [0, 0, 0, 0])
        XCTAssertEqual(sample(separated, x: 632), [255, 0, 0, 255])
        let edge = sample(separated, x: 631)
        XCTAssertEqual(Int(edge[3]), 33, accuracy: 2)
        XCTAssertEqual(Int(edge[0]), 4, accuracy: 2)
        XCTAssertEqual(Int(sample(separated, x: 640)[2]), 52, accuracy: 8)
    }

    func testImageOpacityOnlyFadesItsOwnPaintWhileGroupOpacityAndVisibilityPropagate() throws {
        func load(visible: Bool) throws -> SceneComposition {
            let layers: [Object] = [
                ["image": "black.png"],
                ["id": 1, "empty": true, "origin": "12 12 0", "alpha": 0.5],
                ["id": 2, "parent": 1, "image": "blue.png", "size": "4 4",
                 "alpha": 0.25, "visible": visible],
                ["id": 3, "parent": 2, "image": "red.png", "size": "4 4",
                 "alpha": 0.5, "origin": "6 0 0"],
                ["parent": 3, "image": "white.png", "size": "4 4", "origin": "0 6 0"]
            ]
            let url = directory.appendingPathComponent("scene.json")
            try JSONSerialization.data(withJSONObject: ["objects": layers]).write(to: url)
            return try SceneComposition(archive: SceneArchive(manifestURL: url))
        }
        let scene = try load(visible: true)
        XCTAssertEqual(Int(try pixel(scene, x: 12, y: 12)[2]), 32, accuracy: 1)
        XCTAssertEqual(Int(try pixel(scene, x: 18, y: 12)[0]), 64, accuracy: 1)
        XCTAssertEqual(Int(try pixel(scene, x: 18, y: 18)[0]), 128, accuracy: 1)
        XCTAssertEqual(try pixel(load(visible: false), x: 18, y: 18)[0], 0)
    }

    func testInvisiblePaintOnSolidPivotKeepsChildTransformAndAncestorVisibility() throws {
        func write(_ name: String, _ json: Object) throws {
            try JSONSerialization.data(withJSONObject: json).write(to: directory.appendingPathComponent(name))
        }
        try write("pivot.json", ["solidlayer": true, "material": "flat.json"])
        try write("flat.json", ["passes": [["shader": "flat"]]])
        func load(visible: Bool) throws -> SceneComposition {
            let layers: [Object] = [
                ["image": "black.png"],
                ["id": 1, "empty": true, "origin": "12 12 0", "alpha": 0.5],
                ["id": 2, "parent": 1, "image": "pivot.json", "alpha": 0, "visible": visible,
                 "angles": "0 0 90", "size": "8 8"],
                ["parent": 2, "image": "red.png", "origin": "4 0 0", "size": "2 2"]
            ]
            try write("scene.json", ["objects": layers])
            return try SceneComposition(archive: SceneArchive(manifestURL: directory.appendingPathComponent("scene.json")))
        }
        let active = try load(visible: true)
        XCTAssertEqual(Int(try pixel(active, x: 12, y: 16)[0]), 128, accuracy: 1)
        XCTAssertEqual(try pixel(active, x: 16, y: 12)[0], 0)
        XCTAssertEqual(try pixel(load(visible: false), x: 12, y: 16)[0], 0)
    }

    func testImageReflectionVariantRequiresMapOrExplicitStrength() throws {
        try requireMeshOutput()
        func reflectivity(maps: [Any], values: Object = [:]) throws -> Double? {
            _ = try scene("genericimage4", maps: maps, flags: ["LIGHTING": 1, "REFLECTION": 1], parameters: values)
            let archive = try SceneArchive(manifestURL: directory.appendingPathComponent("scene.json"))
            return try SceneResources(archive).material("surface.json", bindings: Bindings([:])).reflectivity
        }
        XCTAssertEqual(try reflectivity(maps: ["red.png"]), 0)
        XCTAssertEqual(try reflectivity(maps: ["red.png", NSNull(), "blue.png"]), 1)
        XCTAssertEqual(try reflectivity(maps: ["red.png"], values: ["reflectivity": 0.5]), 0.5)
    }

    func testLitBackgroundDoesNotReflectTheEmptyCanvas() throws {
        try requireMeshOutput()
        func load(_ enabled: Bool) throws -> SceneComposition {
            try scene("genericimage4", maps: ["red.png"], flags: ["LIGHTING": 1, "REFLECTION": 1],
                      parameters: ["reflectivity": 1], reflections: enabled)
        }
        XCTAssertEqual(try pixel(load(true)), try pixel(load(false)))
    }

    func testEmissiveImageKeepsAuthoredMidtones() throws {
        try requireMeshOutput()
        let image = try scene("genericimage4", maps: ["side.png", NSNull(), "black.png"],
                              flags: ["LIGHTING": 1], parameters: ["emissivebrightness": 1])
        let frame = try image.frame(at: 0, size: size, pointer: nil)
        var rgba = [UInt8](repeating: 0, count: 4)
        context.render(frame, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: 12, y: 12, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertEqual(Int(rgba[0]), 255, accuracy: 1)
        XCTAssertEqual(Int(rgba[1]), 128, accuracy: 2)
        XCTAssertEqual(Int(rgba[2]), 128, accuracy: 2)
    }

    func testLitEffectPlaneUsesThePhysicalPagePivotWithoutMovingPlainArtwork() throws {
        try requireMeshOutput()
        // Red BC1 blocks on a 32 x 32 page, cropped to the top-left 24 x 24.
        var data = Data("TEXV0005\0TEXI0001\0".utf8)
        func words(_ values: [UInt32]) {
            for word in values { withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) } }
        }
        words([7, 2, 32, 32, 24, 24, 0])
        data.append(contentsOf: "TEXB0003\0".utf8)
        words([1, .max, 1, 32, 32, 0, 0, 512])
        for _ in 0..<64 { words([0xf800, 0]) }
        try data.write(to: directory.appendingPathComponent("page.tex"))
        let opacity: Object = ["file": "effects/opacity/effect.json",
                               "passes": [["constantshadervalues": ["alpha": 1]]]]
        func make(_ lit: Int, _ effects: [Object]) throws -> SceneComposition {
            try scene("genericimage4", maps: ["page.tex"], flags: ["LIGHTING": lit],
                      parameters: [:], effects: effects, ambient: "1 1 1")
        }
        let lit = try make(1, [opacity])
        XCTAssertGreaterThan(try pixel(lit, x: 18, y: 5)[0], 220)
        XCTAssertGreaterThan(try pixel(lit, x: 22, y: 5)[1], 220)
        XCTAssertGreaterThan(try pixel(lit, x: 18, y: 2)[1], 220)
        XCTAssertGreaterThan(try pixel(make(1, []), x: 22, y: 2)[0], 220)
        XCTAssertGreaterThan(try pixel(make(0, [opacity]), x: 22, y: 2)[0], 220)
    }

    func testLitScrollRetainsOpacityAndSceneCoverage() throws {
        try requireMeshOutput()
        let scroll: Object = ["file": "effects/scroll/effect.json",
                              "passes": [["constantshadervalues": ["speedx": 0.5, "speedy": 0]]]]
        let graph = try scene("genericimage4", maps: ["split.png"], flags: ["LIGHTING": 1],
                              parameters: [:], effects: [scroll], ambient: "1 1 1", layerAlpha: 0.5)
        let red = try pixel(graph, x: 9)
        let blue = try pixel(graph, at: 1, x: 9)
        XCTAssertGreaterThan(red[0], 100)
        XCTAssertGreaterThan(blue[2], 100)
        XCTAssertGreaterThan(red[1], 100)
        XCTAssertEqual(red[1], blue[1], accuracy: 2)
        XCTAssertEqual(blue[0], 0)
    }

    func testLitImageBatchPreservesDisplaySpaceFade() throws {
        try requireMeshOutput()
        let pass: Object = ["shader": "genericimage4", "textures": ["white.png"], "combos": ["LIGHTING": 1]]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: directory.appendingPathComponent("lit.json"))
        let lit: Object = ["image": "lit.json", "size": "24 24"]
        let black: Object = ["image": "black.png", "size": "24 24", "alpha": 0.5]
        var layers = [lit]
        // Exceed the mesh pass limit so a regular image must also be
        // promoted to a plane. The last black overlay stays independent.
        for _ in 0..<MeshPass.batchLimit { layers.append(contentsOf: [black, lit]) }
        layers.append(black)
        let general: Object = ["orthogonalprojection": ["width": 24, "height": 24], "ambientcolor": "1 1 1"]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: ["objects": layers, "general": general]).write(to: url)
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: url))
        XCTAssertFalse(scene.requiresLinearColor)
        let image = try scene.frame(at: 0, size: size, pointer: nil)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let display = CIContext(options: [.workingColorSpace: space])
        var rgba = [UInt8](repeating: 0, count: 4)
        display.render(image, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: 12, y: 12, width: 1, height: 1),
                       format: .RGBA8, colorSpace: space)
        XCTAssertEqual(Int(rgba[0]), 128, accuracy: 2)
    }

    func testExportedPlaneLightsRotateInPlaneAndUseAuthoredConeLimits() throws {
        let quality = SceneQuality(postProcessing: true, shadows: true, reflections: true,
                                   volumetrics: true, instancedParticles: true)
        func sample(_ name: String, planar: Bool) throws -> MeshLight {
            let source: Object = ["light": name, "innercone": 15, "outercone": 40]
            let light = try SceneLight(source, bindings: Bindings([:]), planar: planar)
            return light.sample(time: 0, position: .zero, angles: Vector(0, 0, -90, 0),
                                color: .white, scale: 1, quality: quality)
        }
        let spot = try sample("lspot", planar: true)
        XCTAssertEqual(spot.directionAndCone.y, 1, accuracy: 0.0001)
        XCTAssertEqual(spot.directionAndCone.z, 0, accuracy: 0.0001)
        XCTAssertEqual(spot.directionAndCone.w, cos(40 * Float.pi / 180), accuracy: 0.0001)
        XCTAssertEqual(spot.effects.w, cos(15 * Float.pi / 180), accuracy: 0.0001)
        XCTAssertEqual(try sample("ldirectional", planar: true).directionAndCone.y, 1, accuracy: 0.0001)
        XCTAssertEqual(try sample("lspot", planar: false).directionAndCone.z, 1, accuracy: 0.0001)
        XCTAssertEqual(try sample("spot", planar: true).directionAndCone.z, 1, accuracy: 0.0001)
    }

    func testImageDepthFlagsCanPreservePaintOrderAcrossWarpedLayers() throws {
        try requireMeshOutput()
        func render(near: Object = [:], far: Object = [:]) throws -> [UInt8] {
            for (name, state) in [("red", near), ("blue", far)] {
                var pass = state
                pass["shader"] = "genericimage3"
                pass["textures"] = [name + ".png"]
                let data = try JSONSerialization.data(withJSONObject: ["passes": [pass]])
                try data.write(to: directory.appendingPathComponent(name + ".json"))
            }
            // Tilt the images to exercise the mesh path with nonzero vertex Z.
            let layers: [Object] = [
                ["image": "red.json", "origin": "12 12 4", "angles": "0 0.1 0"],
                ["image": "blue.json", "origin": "12 12 0", "angles": "0 0.1 0"]
            ]
            let url = directory.appendingPathComponent("scene.json")
            try JSONSerialization.data(withJSONObject: ["objects": layers]).write(to: url)
            return try pixel(SceneComposition(archive: SceneArchive(manifestURL: url)))
        }
        XCTAssertEqual(try render(), [255, 0, 0, 255])
        XCTAssertEqual(try render(near: ["depthwrite": "disabled"]), [0, 0, 255, 255])
        XCTAssertEqual(try render(far: ["depthtest": "disabled"]), [0, 0, 255, 255])
        let disabled: Object = ["depthtest": "disabled", "depthwrite": "disabled"]
        XCTAssertEqual(try render(near: disabled), [0, 0, 255, 255])
        XCTAssertEqual(try render(far: disabled), [0, 0, 255, 255])
        XCTAssertEqual(try render(near: ["depthtesting": "disabled"], far: ["depthwriting": "disabled"]),
                       [255, 0, 0, 255])
    }

    func testGenericImage2ReflectionMaskAndQualitySwitch() throws {
        try requireMeshOutput()
        func load(_ map: String, enabled: Bool = true) throws -> SceneComposition {
            try scene("genericimage2", maps: ["red.png", NSNull(), map],
                      flags: ["LIGHTING": 0, "REFLECTION": 1, "VERSION": 2],
                      parameters: ["reflectivity": 1, "roughness": 0.2], reflections: enabled)
        }
        let reflection = try pixel(load("blue.png"))
        XCTAssertGreaterThan(reflection[1], 200)
        XCTAssertLessThan(reflection[0], 80)
        XCTAssertEqual(try pixel(load("black.png")), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(load("blue.png", enabled: false)), [255, 0, 0, 255])
    }

    func testUnlitImageReflectionRespectsMetalTintAndPartialMaskAtHighGain() throws {
        try requireMeshOutput()
        let mask = CIImage(color: CIColor(red: 0, green: 0, blue: 0.25))
            .cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: mask, to: directory.appendingPathComponent("partial.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        func render(_ map: String, metal: Double, gain: Double) throws -> [UInt8] {
            let image = try scene("genericimage2", maps: ["red.png", NSNull(), map],
                                  flags: ["REFLECTION": 1, "VERSION": 2],
                                  parameters: ["reflectivity": gain, "metallic": metal, "roughness": 0])
            return try pixel(image)
        }
        // Green light reflected by a saturated red metal loses its green channel.
        XCTAssertGreaterThan(try render("blue.png", metal: 0, gain: 1)[1], 230)
        XCTAssertLessThan(try render("blue.png", metal: 1, gain: 1)[1], 5)
        let regular = try render("partial.png", metal: 0, gain: 1)
        let bright = try render("partial.png", metal: 0, gain: 2)
        XCTAssertGreaterThan(bright[1], regular[1])
        XCTAssertEqual(bright[0], regular[0])
    }

    func testGenericImage3SpecularTintAndNormalMap() throws {
        try requireMeshOutput()
        let light: Object = ["light": "directional", "intensity": 16]
        func load(_ maps: [Any]) throws -> SceneComposition {
            try scene("genericimage3", maps: maps, flags: ["LIGHTING": 1],
                      parameters: ["specularTint": "0 0 1", "roughness": 0.5], lights: [light])
        }
        let flat = try pixel(load(["black.png"]))
        XCTAssertEqual(flat[0], 0)
        XCTAssertEqual(flat[1], 0)
        XCTAssertGreaterThan(flat[2], 100)
        let tilted = try pixel(load(["black.png", "side.png"]))
        XCTAssertLessThan(tilted[2], 10)
        XCTAssertThrowsError(try load(["black.png", NSNull(), NSNull(), "blue.png"]))
    }

    func testFixedTintUsesOnlyTextureAndBindingsWithoutShaderSource() throws {
        let folder = directory.appendingPathComponent("workshop/123")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: directory.appendingPathComponent("white.png"),
                                         to: folder.appendingPathComponent("color.png"))
        func load(_ parameters: Object, version: Int = 2) throws -> SceneComposition {
            try scene("workshop/123/tint", maps: ["workshop/123/color.png"],
                      flags: ["version": version], parameters: parameters)
        }
        let controls: Object = ["color": ["user": "tint", "value": "1 0 0"], "Alpha": 1, "unused caption": 0]
        let tint = try load(controls)
        XCTAssertEqual(try pixel(tint), [255, 0, 0, 255])
        try tint.update(properties: ["tint": "0 0 1"])
        XCTAssertEqual(try pixel(tint), [0, 0, 255, 255])
        XCTAssertThrowsError(try load(controls, version: 3))
        XCTAssertThrowsError(try load(["color": "1 0 0", "alpha": 1, "unknown": 0]))
    }

    func testFixedScrollFlowAndSwayAreBoundedAndAnimated() throws {
        let settings: Object = ["Amount": 1, "Speed": 0.25, "Power": 1, "Bright": 1]
        let scroll = try scene("genericimage", maps: ["split.png"], flags: [:], parameters: ["Scroll 1 X": 0.5])
        let flow = try scene("flowimage", maps: ["split.png", "white.png"], flags: [:], parameters: settings)
        let sway = try scene("swayimage", maps: ["split.png", "white.png"], flags: [:], parameters: settings)
        for material in [scroll, flow, sway] {
            XCTAssertFalse(material.isStatic)
            XCTAssertGreaterThan(try pixel(material)[2], 200)
        }
        // Only a scrolling texture wraps. The flow map displaces to the right
        // and must not pull the red stripe onto the opposite edge.
        XCTAssertGreaterThan(try pixel(scroll, at: 1)[0], 240)
        XCTAssertEqual(try pixel(flow, at: 1, x: 23), [0, 0, 255, 255])
        XCTAssertGreaterThan(Int(try pixel(flow, x: 10)[0]) - Int(try pixel(flow, at: 1, x: 10)[0]), 50)
        XCTAssertEqual(try pixel(flow, x: 10), try pixel(flow, at: 2, x: 10))
        XCTAssertGreaterThan(Int(try pixel(sway, x: 11)[0]) - Int(try pixel(sway, at: 0.5, x: 11)[0]), 90)
        XCTAssertThrowsError(try scene("flowimage", maps: ["split.png"], flags: [:], parameters: settings))
    }

    func testFlowClampsNegativeOffsetsAndCrossfadesAtPhaseReset() throws {
        let negative = try scene("flowimage", maps: ["split.png", "black.png"], flags: [:],
                                 parameters: ["Amount": 2, "Speed": 0.25])
        XCTAssertEqual(try pixel(negative, at: 1, x: 0), [255, 0, 0, 255])
        // The contribution that jumps from maximum displacement to zero
        // has zero weight on both sides of the restart.
        for x in [CGFloat(12), 13, 14, 15] {
            let before = try pixel(negative, at: 1.9999, x: x)
            let after = try pixel(negative, at: 2.0001, x: x)
            XCTAssertEqual(Int(before[0]), Int(after[0]), accuracy: 1)
        }
        let still = try scene("swayimage", maps: ["split.png", "black.png"], flags: [:],
                              parameters: ["Amount": 4, "Speed": 1])
        XCTAssertEqual(try pixel(still, at: 0.5, x: 11), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(still, at: 0.5, x: 12), [0, 0, 255, 255])
    }

    func testFlowMapVerticalAxisUsesTopLeftOriginAndRespectsZeroSpeed() throws {
        let rect = CGRect(origin: .zero, size: size)
        let bottom = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 24, height: 12))
        let split = bottom.composited(over: CIImage(color: .blue).cropped(to: rect))
        try context.writePNGRepresentation(of: split, to: directory.appendingPathComponent("horizontal.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let down = try scene("flowimage", maps: ["horizontal.png", "white.png"], flags: [:],
                             parameters: ["Amount": 1, "Speed": 0])
        XCTAssertTrue(down.isStatic)
        XCTAssertEqual(try pixel(down, y: 12), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(down, y: 14), [0, 0, 255, 255])
    }

    func testLayeredFlowRespectsOcclusionAndIndependentRates() throws {
        let rates: Object = ["Amount": 1, "Speed0": 0.25, "Speed1": 0.15, "Speed2": 0.2]
        func layered(_ middle: String, _ front: String) throws -> SceneComposition {
            try scene("flowimage", maps: ["white.png", "red.png", middle, front], flags: [:], parameters: rates)
        }
        XCTAssertEqual(try pixel(layered("blue.png", "clear.png")), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(layered("clear.png", "blue.png")), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(layered("clear.png", "clear.png")), [255, 0, 0, 255])
        let layers = try layered("blue.png", "split.png")
        XCTAssertFalse(layers.isStatic)
        XCTAssertGreaterThan(try pixel(layers)[2], 240)
        XCTAssertGreaterThan(try pixel(layers, at: 0.5, x: 10)[0], 135)
        XCTAssertEqual(try pixel(layers, x: 10), try pixel(layers, at: 2.5, x: 10))
    }

    func testShakeReadsDirectionThenTimeOffsetThenOpacity() throws {
        func load(_ mask: String, bounds: String = "0 1") throws -> SceneComposition {
            let settings: Object = ["speed": 1, "strength": 0.32, "bounds": bounds]
            let pass: Object = ["constantshadervalues": settings,
                                "textures": [NSNull(), "side.png", "black.png", mask]]
            let effect: Object = ["file": "effects/shake/effect.json", "passes": [pass]]
            return try scene("genericimage", maps: ["split.png"], flags: [:], parameters: [:], effects: [effect])
        }
        let shake = try load("white.png")
        XCTAssertEqual(try pixel(shake, at: 0, x: 10), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(shake, at: .pi / 2, x: 10), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(shake, at: 3 * .pi / 2, x: 13), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(load("black.png"), at: .pi / 2, x: 10), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(load("white.png", bounds: "0.5 0.5"), at: .pi / 2, x: 10), [255, 0, 0, 255])
    }

    private func movement(_ name: String, _ values: Object, _ maps: [String],
                          combos: Object = [:]) throws -> SceneComposition {
        var textures: [Any] = [NSNull()]
        textures.append(contentsOf: maps)
        let pass: Object = ["constantshadervalues": values, "combos": combos, "textures": textures]
        let effect: Object = ["file": "effects/\(name)/effect.json", "passes": [pass]]
        return try scene("genericimage", maps: ["split.png"], flags: [:], parameters: [:], effects: [effect])
    }

    func testRefractingPanelClipsItsChildToTheLocalCapture() throws {
        let folder = directory.appendingPathComponent("models/util")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pass: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: folder.appendingPathComponent("composelayer.json"))
        let effect: Object = ["file": "effects/refraction/effect.json",
                              "passes": [Object(), ["textures": [NSNull(), NSNull(), "side.png"],
                                          "constantshadervalues": ["strength": 0.01]]]]
        let group: Object = ["id": 2, "image": "models/util/composelayer.json",
                             "size": "12 8", "origin": "12 12", "effects": [effect]]
        let objects: [Object] = [["image": "red.png", "size": "24 24"], group,
                                 ["parent": 2, "image": "white.png", "size": "24 24", "origin": "0 0"]]
        let scene: Object = ["general": ["orthogonalprojection": ["width": 24, "height": 24]], "objects": objects]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: url)
        let graph = try SceneComposition(archive: SceneArchive(manifestURL: url))
        XCTAssertEqual(try pixel(graph), [255, 255, 255, 255])
        XCTAssertEqual(try pixel(graph, x: 3), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(graph, y: 18), [255, 0, 0, 255])
    }

    func testOversizedCompositionKeepsTintMaskInLayerCoordinates() throws {
        let folder = directory.appendingPathComponent("models/util")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pass: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: folder.appendingPathComponent("composelayer.json"))
        let paint: Object = ["textures": [NSNull(), "split.png"], "constantshadervalues": ["color": "0 0 0"]]
        let tint: Object = ["file": "effects/tint/effect.json", "passes": [paint]]
        let layer: Object = ["image": "models/util/composelayer.json", "size": "24 24",
                             "origin": "7 12", "scale": "2 2 1", "effects": [tint]]
        let base: Object = ["image": "white.png", "size": "24 24"]
        let scene: Object = ["general": ["orthogonalprojection": ["width": 24, "height": 24]],
                             "objects": [base, layer]]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: url)
        let graph = try SceneComposition(archive: SceneArchive(manifestURL: url))
        // The painted half ends at the layer center (7), even though both
        // edges of the composition extend beyond the 24-pixel viewport.
        XCTAssertEqual(try pixel(graph, x: 4), [0, 0, 0, 255])
        XCTAssertEqual(try pixel(graph, x: 9), [255, 255, 255, 255])
    }

    func testAdjustableCompositionCapturesAndClipsBeforeScrolling() throws {
        let folder = directory.appendingPathComponent("models/util")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pass: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: folder.appendingPathComponent("composelayer.json"))
        let scroll: Object = ["file": "effects/scroll/effect.json",
                              "passes": [["constantshadervalues": ["speedx": 0.5, "speedy": 0]]]]
        let group: Object = ["id": 2, "image": "models/util/composelayer.json",
                             "size": "16 12", "origin": "12 12", "effects": [scroll]]
        let base: Object = ["image": "split.png", "size": "24 24"]
        let stripe: Object = ["parent": 2, "image": "white.png", "size": "4 24", "origin": "-6 0"]
        let scene: Object = ["general": ["orthogonalprojection": ["width": 24, "height": 24]],
                             "objects": [base, group, stripe]]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: url)
        let graph = try SceneComposition(archive: SceneArchive(manifestURL: url))
        XCTAssertEqual(try pixel(graph, x: 5), [255, 255, 255, 255])
        XCTAssertEqual(try pixel(graph, at: 1, x: 5), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(graph, at: 1, x: 10), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(graph, at: 1, x: 18), [255, 255, 255, 255])
        XCTAssertEqual(try pixel(graph, at: 1, x: 5, y: 3), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(graph, at: 1, x: 22), [0, 0, 255, 255])
    }

    func testTransparentCompositionClipsAndScrollsDescendantsThroughAnUnpaintedPivot() throws {
        let folder = directory.appendingPathComponent("models/util")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pass: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: folder.appendingPathComponent("composelayer.json"))
        let scroll: Object = ["file": "effects/scroll/effect.json",
                              "passes": [["constantshadervalues": ["speedx": 0.5, "speedy": 0]]]]
        let layers: [Object] = [
            ["image": "split.png", "size": "24 24"],
            ["id": 1, "empty": true, "alpha": 0.5],
            ["id": 2, "parent": 1, "image": "models/util/composelayer.json",
             "size": "16 12", "copybackground": false, "effects": [scroll]],
            ["parent": 3, "image": "white.png", "size": "4 24"],
            ["id": 3, "parent": 2, "image": "black.png", "origin": "-6 0", "alpha": 0],
            ["image": "red.png", "size": "2 2", "origin": "17 12"]
        ]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: ["objects": layers]).write(to: url)
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: url))
        // The Metal canvas blends in display space. The test context
        // reads that 50% green channel back as linear light.
        let halfGreen = Int((pow((0.5 + 0.055) / 1.055, 2.4) * 255).rounded())
        XCTAssertEqual(Int(try pixel(scene, x: 5)[1]), halfGreen, accuracy: 2)
        XCTAssertEqual(try pixel(scene, x: 5, y: 3), [255, 0, 0, 255])
        // The underlying split must stay put. Only the white stripe wraps.
        XCTAssertEqual(try pixel(scene, at: 1, x: 5), [255, 0, 0, 255])
        XCTAssertEqual(Int(try pixel(scene, at: 1, x: 18)[1]), halfGreen, accuracy: 2)
        XCTAssertEqual(try pixel(scene, at: 1, x: 17), [255, 0, 0, 255])
    }

    func testScriptedParentCanRevealTheOnlyArtworkAfterWarmup() throws {
        let layers: [Object] = [
            ["id": 1, "empty": true, "visible": ["value": false,
             "script": "export function update() { return engine.runtime >= 1; }"]],
            ["parent": 1, "image": "red.png", "size": "24 24"]
        ]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: ["objects": layers, "general": ["clearcolor": "0 0 1"]]).write(to: url)
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: url), sceneScriptEnabled: true)
        XCTAssertFalse(scene.isStatic)
        XCTAssertEqual(try pixel(scene), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(scene, at: 1), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(scene, at: 0), [0, 0, 255, 255])
    }

    func testOffscreenCompositionRetainsItsFullScrollPeriod() throws {
        let folder = directory.appendingPathComponent("models/util")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pass: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: folder.appendingPathComponent("composelayer.json"))
        let scroll: Object = ["file": "effects/scroll/effect.json",
                              "passes": [["constantshadervalues": ["speedx": 0.5, "speedy": 0]]]]
        // The quad spans x = 4...36. A quarter turn must shift 8 pixels,
        // even though only twenty of its 32 columns are on screen.
        let group: Object = ["image": "models/util/composelayer.json",
                             "size": "32 12", "origin": "20 12", "effects": [scroll]]
        let base: Object = ["image": "split.png", "size": "24 24", "origin": "19 12"]
        let scene: Object = ["general": ["orthogonalprojection": ["width": 24, "height": 24]],
                             "objects": [base, group]]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: url)
        let graph = try SceneComposition(archive: SceneArchive(manifestURL: url))
        XCTAssertEqual(try pixel(graph, x: 12), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(graph, at: 1, x: 12), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(graph, at: 1, x: 9), [255, 0, 0, 255])
    }

    func testCompositionScrollMovesDescendantsAndWrapsWithinTheParent() throws {
        let pass: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: directory.appendingPathComponent("group.json"))
        let effect: Object = ["file": "effects/scroll/effect.json",
                              "passes": [["constantshadervalues": ["speedx": 0.5, "speedy": 0]]]]
        let group: Object = ["id": 1, "image": "group.json", "size": "16 24", "effects": [effect]]
        let band: Object = ["id": 2, "parent": 1, "image": "split.png", "size": "16 24"]
        let marker: Object = ["parent": 2, "image": "white.png", "size": "2 24", "origin": "-7 0"]
        let fixed: Object = ["image": "red.png", "size": "2 24", "origin": "23 12"]
        let general: Object = ["orthogonalprojection": ["width": 24, "height": 24], "clearcolor": "0 1 0"]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: ["objects": [group, band, marker, fixed], "general": general])
            .write(to: url)
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: url))
        XCTAssertEqual(try pixel(scene, x: 5), [255, 255, 255, 255])
        // One second at 0.5 moves the group left by a quarter width.
        XCTAssertEqual(try pixel(scene, at: 1, x: 5), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(scene, at: 1, x: 10), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(scene, at: 1, x: 17), [255, 255, 255, 255])
        XCTAssertEqual(try pixel(scene, at: 1, x: 1), [0, 255, 0, 255])
        XCTAssertEqual(try pixel(scene, at: 1, x: 23), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(scene, at: 4, x: 5), [255, 255, 255, 255])
    }

    private func rg88(_ x: UInt8, _ y: UInt8) throws -> String {
        var tex = Data("TEXV0005\0TEXI0001\0".utf8)
        func words(_ values: [UInt32]) {
            for word in values { withUnsafeBytes(of: word.littleEndian) { tex.append(contentsOf: $0) } }
        }
        words([8, 2, 1, 1, 1, 1, 0])
        tex.append(contentsOf: "TEXB0003\0".utf8)
        words([1, .max, 1, 1, 1, 0, 0, 2])
        tex.append(contentsOf: [x, y])
        let name = "flow-\(x)-\(y).tex"
        try tex.write(to: directory.appendingPathComponent(name))
        return name
    }

    func testRG88ImagePlaneNormalReconstructsFrontFacingZ() throws {
        try requireMeshOutput()
        func brightness(_ maps: [Any]) throws -> Int {
            let image = try scene("genericimage4", maps: maps, flags: ["LIGHTING": 1],
                                  parameters: [:], lights: [["light": "directional", "intensity": 2]])
            return Int(try pixel(image)[0])
        }
        let flat = try brightness(["white.png"])
        let neutral = try brightness(["white.png", rg88(128, 128)])
        let sideways = try brightness(["white.png", rg88(128, 255)])
        XCTAssertGreaterThan(flat, 40)
        XCTAssertEqual(neutral, flat, accuracy: 3)
        XCTAssertLessThan(sideways, flat / 3)
    }

    func testRG88ShakeHonorsNeutralDirectionAndIndependentChannels() throws {
        // Real two-channel TEX data enters Core Image as gray plus alpha.
        // A neutral vector must never drag an entire layer with it.
        func shake(_ x: UInt8, _ y: UInt8) throws -> SceneComposition {
            try movement("shake", ["strength": 0.4], [rg88(x, y)], combos: ["DIRECTION": 1])
        }
        let neutral = try shake(127, 127)
        for time in [0, Double.pi / 2, Double.pi] {
            XCTAssertGreaterThan(try pixel(neutral, at: time, x: 12)[2], 235)
            XCTAssertGreaterThan(try pixel(neutral, at: time, x: 11)[0], 235)
        }
        for y: UInt8 in [0, 1, 127] {
            XCTAssertEqual(try pixel(shake(255, y), at: .pi / 2, x: 10), [0, 0, 255, 255])
        }
        XCTAssertGreaterThan(try pixel(shake(127, 32), at: .pi / 2, x: 12)[2], 235)
    }

    func testShakeBoundsGateMotionAndCoverageFollowsDisplacedSource() throws {
        let settings: Object = ["speed": 1, "strength": 0.32, "bounds": "0.994 0.997", "friction": "1 3"]
        let forward = try movement("shake", settings, ["side.png"], combos: ["DIRECTION": 1])
        let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        XCTAssertEqual(try pixel(forward, at: 0, x: 10), red)
        // The rising half's cubic friction is still below the narrow window.
        XCTAssertEqual(try pixel(forward, at: .pi / 2 - 0.05, x: 10), red)
        XCTAssertEqual(try pixel(forward, at: .pi / 2 + 0.05, x: 10), blue)
        XCTAssertEqual(try pixel(forward, at: .pi, x: 10), red)
        let reverse = try movement("shake", settings, ["side.png"], combos: ["DIRECTION": 2])
        XCTAssertEqual(try pixel(reverse, at: 0, x: 13), red)
        // The source moves across the red-channel coverage boundary. The
        // original texel survives even though the destination mask is white.
        let clipped = try movement("shake", settings, ["side.png", "black.png", "split.png"],
                                   combos: ["DIRECTION": 1])
        XCTAssertEqual(try pixel(clipped, at: .pi / 2 + 0.05, x: 10), red)
    }

    func testLegacyWaterPerspectiveIncreasesTravelAwayFromTheCenterLine() throws {
        let settings: Object = ["speed": 1, "strength": 0.03, "scale": 0, "direction": 0, "perspective": 0.2]
        let wave = try movement("waterwaves", settings, ["white.png"])
        let projected = try movement("waterwaves", settings, ["white.png"], combos: ["PERSPECTIVE": 1])
        let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        XCTAssertEqual(try pixel(wave, at: .pi / 2, x: 10), red)
        XCTAssertEqual(try pixel(wave, at: .pi / 2, x: 10, y: 0), blue)
        XCTAssertEqual(try pixel(wave, at: .pi / 2, x: 10, y: 23), blue)
        XCTAssertEqual(try pixel(projected, at: .pi / 2, x: 10, y: 0), red)
    }

    func testWaterWavesTravelAcrossNormalizedUVAndUsePerpendicularDisplacement() throws {
        let settings: Object = ["speed": 1, "strength": 0.32, "scale": Double.pi, "direction": 0,
                                "speed2": 0, "scale2": 0]
        let wave = try movement("waterwaves", settings, ["white.png"])
        let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
        XCTAssertEqual(try pixel(wave, at: 0, x: 10), blue)
        XCTAssertEqual(try pixel(wave, at: 0, x: 10, y: 23), red)
        XCTAssertEqual(try pixel(wave, at: .pi, x: 13), red)
        let still = try movement("waterwaves", settings, ["white.png"], combos: ["DUALWAVES": 1])
        XCTAssertEqual(try pixel(still, at: 0, x: 10), red)
        let identity = try movement("waterwaves", settings, ["white.png"], combos: ["PERSPECTIVE": 1])
        XCTAssertEqual(try pixel(identity, at: 0, x: 10), blue)
        let masked = try movement("waterwaves", settings, ["black.png"])
        XCTAssertEqual(try pixel(masked, x: 10), red)
    }

    func testFoliageSeparatesSpatialPhaseFromTheTimeBands() throws {
        let settings: Object = ["speeduv": 1, "strength": 0.95, "phase": 0, "ratio": 0.03]
        let sway = try movement("foliagesway", settings, ["white.png", "black.png"])
        XCTAssertEqual(try pixel(sway, at: 0, x: 10), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(sway, at: .pi / 2, x: 10), [0, 0, 255, 255])
        let noAsset = try movement("foliagesway", settings, ["white.png"])
        XCTAssertEqual(try pixel(noAsset, at: .pi / 2, x: 10), [0, 0, 255, 255])
    }

    func testFoliageAndPulseSampleNoiseChannelsIndependentlyOfAlpha() throws {
        let field = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.25))
            .cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: field, to: directory.appendingPathComponent("field.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let settings: Object = ["speeduv": 1, "strength": 0.95, "phase": 0.5, "ratio": 0.03]
        let sway = try movement("foliagesway", settings, ["white.png", "field.png"])
        let opaque = try movement("foliagesway", settings, ["white.png", "white.png"])
        for x in 6...17 {
            XCTAssertEqual(try pixel(sway, x: CGFloat(x)), try pixel(opaque, x: CGFloat(x)))
        }
        let values: Object = ["amount": 0, "noiseamount": 0.5, "power": 1]
        let combos: Object = ["PULSEALPHA": 1, "PULSECOLOR": 0]
        let pulse = try movement("pulse", values, ["field.png"], combos: combos)
        let reference = try movement("pulse", values, ["white.png"], combos: combos)
        XCTAssertEqual(try pixel(pulse, x: 6), try pixel(reference, x: 6))
    }

    func testReflectionRotatesAfterFlippingAndDefaultsToAdditiveLight() throws {
        let turn: Object = ["direction": Double.pi / 2]
        let add = try movement("reflection", turn, ["white.png"])
        let replace = try movement("reflection", turn, ["white.png"], combos: ["BLENDMODE": 0])
        // The bottom half samples the right (blue) side of the image.
        XCTAssertEqual(try pixel(add, x: 6, y: 5), [255, 0, 255, 255])
        XCTAssertEqual(try pixel(replace, x: 6, y: 5), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(replace, x: 6, y: 18), [255, 0, 0, 255])
        let projected = try movement("reflection", turn, ["white.png"],
                                     combos: ["PERSPECTIVE": 1, "BLENDMODE": 0])
        XCTAssertEqual(try pixel(projected, x: 6, y: 5), [255, 0, 0, 255])
    }

    func testLitShakePlacesTheWarpedSourceWithoutAPrefilter() throws {
        // Half-pixel placement centers the red texel on output pixel 12.
        // Reducing to 24 pixels before placement loses the line.
        let blue = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 45, height: 45))
        let red = CIImage(color: .red).cropped(to: CGRect(x: 22, y: 0, width: 1, height: 45))
        try context.writePNGRepresentation(of: red.composited(over: blue),
                                           to: directory.appendingPathComponent("line.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let pass: Object = ["constantshadervalues": ["strength": 0], "textures": [NSNull(), "side.png"]]
        let shake: Object = ["file": "effects/shake/effect.json", "passes": [pass]]
        let graph = try scene("genericimage4", maps: ["line.png"], flags: ["LIGHTING": 1],
                              parameters: [:], effects: [shake], ambient: "1 1 1", origin: "12.5 12 0")
        XCTAssertGreaterThan(try pixel(graph)[0], 200)
        XCTAssertLessThan(try pixel(graph, x: 11)[0], 5)
        XCTAssertLessThan(try pixel(graph, x: 13)[0], 5)
    }

    func testSurfaceWarpFiltersTheDisplacedTexelFootprintAcrossVisibilityChanges() throws {
        // The 3:1 reduction maps output pixel 12 to source pixel 37.
        // The red line covers one third of the footprint. The test context
        // reads linear RGB, so the encoded 85 and 170 become 23 and 103.
        let background = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 72, height: 72))
        let line = CIImage(color: .red).cropped(to: CGRect(x: 37, y: 0, width: 1, height: 72))
        try context.writePNGRepresentation(of: line.composited(over: background),
                                           to: directory.appendingPathComponent("fine.png"), format: .RGBA8,
                                           colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        func load(_ visible: Any) throws -> SceneComposition {
            let pass: Object = ["constantshadervalues": ["strength": 0], "textures": [NSNull(), "side.png"]]
            let effect: Object = ["file": "effects/shake/effect.json", "passes": [pass], "visible": visible]
            return try scene("genericimage", maps: ["fine.png"], flags: [:], parameters: [:], effects: [effect])
        }
        let fixed = try load(true)
        let sample = try pixel(fixed)
        XCTAssertEqual(Int(sample[0]), 23, accuracy: 1)
        XCTAssertEqual(Int(sample[2]), 103, accuracy: 1)
        XCTAssertEqual(try pixel(fixed, at: 1), sample)
        XCTAssertEqual(try pixel(fixed, x: 11), [0, 0, 255, 255])
        let hidden = try pixel(load(false))
        XCTAssertLessThan(hidden[0], 180)
        let timeline: Object = ["mode": "single", "fps": 1,
                                "keyframes": [["frame": 0, "value": 0], ["frame": 1, "value": 1]]]
        let changing = try load(["value": 0, "animation": timeline])
        XCTAssertEqual(try pixel(changing), hidden)
        // A visibility track retains the original mip path on both sides
        // of the transition, even when the surface is currently active.
        XCTAssertLessThan(try pixel(changing, at: 1)[0], 180)
    }
}
