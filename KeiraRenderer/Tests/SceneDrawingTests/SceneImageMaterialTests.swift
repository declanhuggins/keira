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
                       lights: [Object] = [], reflections: Bool = true) throws -> SceneComposition {
        let material = directory.appendingPathComponent("surface.json")
        let pass: Object = ["shader": shader, "textures": maps, "combos": flags,
                            "blending": "translucent", "constantshadervalues": parameters]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]]).write(to: material)
        let general: Object = ["orthogonalprojection": ["width": 24, "height": 24],
                               "ambientcolor": "0 0 0", "clearcolor": "0 1 0"]
        let scene: Object = ["objects": [["image": "surface.json", "size": "24 24"]] + lights, "general": general]
        let url = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: scene).write(to: url)
        return try SceneComposition(archive: SceneArchive(manifestURL: url), reflections: reflections)
    }

    private func pixel(_ scene: SceneComposition, at time: Double = 0) throws -> [UInt8] {
        let image = try scene.frame(at: time, size: size, pointer: nil)
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 12, y: 12, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return bytes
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
            XCTAssertGreaterThan(try pixel(material)[2], 120)
            XCTAssertGreaterThan(try pixel(material, at: 1)[0], 90)
        }
        let rates: Object = ["Amount": 1, "Speed": 0.25, "Speed0": 0.25, "Speed1": 0.15, "Speed2": 0.2]
        let layers = try scene("flowimage", maps: ["white.png", "split.png", "split.png", "split.png"],
                               flags: [:], parameters: rates)
        XCTAssertGreaterThan(try pixel(layers)[2], 240)
        XCTAssertGreaterThan(try pixel(layers, at: 1)[0], 240)
        XCTAssertThrowsError(try scene("flowimage", maps: ["split.png"], flags: [:], parameters: settings))
    }
}
