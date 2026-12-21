// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class StockEffectParameterTests: XCTestCase {
    private func resources() throws -> SceneResources {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appending(path: "scene.json")
        try Data("{}".utf8).write(to: manifest)
        return try SceneResources(SceneArchive(manifestURL: manifest))
    }

    func testEditorControlsChooseTheSamePassAndPixelsAsCanonicalKeys() throws {
        let source = try resources()
        let context = CIContext()
        let bounds = CGRect(x: 0, y: 0, width: 40, height: 20)
        let image = CIImage(color: .white).cropped(to: CGRect(x: 4, y: 3, width: 12, height: 14))
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        let cases: [(String, Object, Object)] = [
            ("tint", ["Color": "0.4 0.2 0.1"], ["color": "0.4 0.2 0.1"]),
            ("fisheye", ["Distortion": 1.2, "Size": 1], ["distortion": 1.2, "size": 1]),
            ("blurradial", ["ui_editor_properties_center": "0.8 0.2", "scale": 20],
             ["center": "0.8 0.2", "scale": 20]),
            ("edgedetection", ["Outline background": "0.4 0.1 0.8", "Outline color": "1 0 0",
                               "Detection size": 2, "Detection multiply": 5, "Detection threshold": 0.1],
             ["outlinecolorbg": "0.4 0.1 0.8", "outlinecolor": "1 0 0", "size": 2,
              "detectmultiply": 5, "detectthreshold": 0.1])
        ]
        for (name, editor, canonical) in cases {
            func pixels(_ values: Object) throws -> [UInt8] {
                let spec: Object = ["file": "effects/\(name)/effect.json",
                                    "passes": [["constantshadervalues": values]]]
                let effect = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: source))
                let output = try effect.apply(to: image, time: 0, canvas: image)
                var bytes = [UInt8](repeating: 0, count: 40 * 20 * 4)
                context.render(output, toBitmap: &bytes, rowBytes: 160, bounds: bounds, format: .RGBA8,
                               colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                return bytes
            }
            let expected = try pixels(canonical)
            XCTAssertTrue(try pixels(editor) == expected, name)
        }
    }

    func testSpacedScrollPropertiesKeepTheirUserBindings() throws {
        let values: Object = ["Speed X": ["user": "drift", "value": 0], "Speed Y": -0.5]
        let spec: Object = ["file": "effects/scroll/effect.json", "passes": [["constantshadervalues": values]]]
        let effect = try XCTUnwrap(LayerEffect(spec, bindings: Bindings(["drift": "0.25"]), resources: resources()))
        let phase = effect.compositionPhase(at: 1)
        XCTAssertEqual(phase.x, 0.0625, accuracy: 0.0001)
        XCTAssertEqual(phase.y, 0.25, accuracy: 0.0001)
    }

    func testLocalContrastMeasuresNeighborhoodAndUsesTheFinalPassMask() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appending(path: "scene.json")
        try Data("{}".utf8).write(to: manifest)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let bounds = CGRect(x: 0, y: 0, width: 128, height: 32)
        func band(_ red: CGFloat, _ rect: CGRect) -> CIImage {
            CIImage(color: CIColor(red: red / 255, green: 0.5, blue: 0.5)).cropped(to: rect)
        }
        let step = band(160, CGRect(x: 64, y: 0, width: 64, height: 32)).composited(over: band(96, bounds))
        try context.writePNGRepresentation(of: CIImage(color: .black).cropped(to: bounds),
                                           to: root.appending(path: "off.png"), format: .RGBA8,
                                           colorSpace: CGColorSpaceCreateDeviceRGB())
        let source = try SceneResources(SceneArchive(manifestURL: manifest))
        func edge(_ strength: Double, masked: Bool = false, grey: Bool = false, scale: String = "1 1") throws -> [UInt8] {
            let last: Object = ["constantshadervalues": ["strength": strength], "combos": ["GREYSCALE": grey ? 1 : 0],
                                "textures": [NSNull(), masked ? "off.png" : ""] as [Any]]
            let blur: Object = ["constantshadervalues": ["scale": scale]]
            let spec: Object = ["file": "effects/localcontrast/effect.json", "passes": [[:], blur, blur, last]]
            let filter = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: source))
            let output = try filter.apply(to: step, time: 0, canvas: step)
            var bytes = [UInt8](repeating: 0, count: 8)
            context.render(output, toBitmap: &bytes, rowBytes: 8, bounds: CGRect(x: 63, y: 16, width: 2, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let original = try edge(0)
        XCTAssertEqual(try edge(1, masked: true), original)
        for (strength, scale, low, high) in [(1.0, "1 1", 65, 191), (0.5, "1 1", 81, 175), (1, "0 0", 72, 184)] {
            let bytes = try edge(strength, scale: scale)
            XCTAssertEqual(Int(bytes[0]), low, accuracy: 1)
            XCTAssertEqual(Int(bytes[4]), high, accuracy: 1)
            XCTAssertEqual(bytes[1], bytes[5])
        }
        let grey = try edge(1, grey: true)
        XCTAssertLessThan(grey[1], original[1])
        XCTAssertGreaterThan(grey[5], original[5])
    }

    func testLocalContrastReadsTheScaleFromItsBlurPass() throws {
        let source = try resources()
        let context = CIContext()
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 16)
        let image = CIImage(color: CIColor(red: 0.6, green: 0.6, blue: 0.6))
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
            .composited(over: CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)).cropped(to: bounds))
        func pixels(_ scale: String, stage: Int) throws -> [UInt8] {
            var passes: [Object] = [[:], [:], [:], ["constantshadervalues": ["Strength": 1.5]]]
            passes[stage] = ["constantshadervalues": ["Scale": scale]]
            let spec: Object = ["file": "effects/localcontrast/effect.json", "passes": passes]
            let layer = try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: source))
            let output = try layer.apply(to: image, time: 0, canvas: image)
            var bytes = [UInt8](repeating: 0, count: 32 * 16 * 4)
            context.render(output, toBitmap: &bytes, rowBytes: 128, bounds: bounds, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return bytes
        }
        let wide = try pixels("8 8", stage: 1)
        XCTAssertTrue(try pixels("8 8", stage: 0) == wide)
        XCTAssertTrue(try pixels("1 1", stage: 1) != wide)
    }

    func testAliasesAreScopedToStockPathsAndAmbiguityIsDeterministic() throws {
        func controls(_ path: String, _ values: Object) throws -> Object {
            let spec: Object = ["passes": [["constantshadervalues": values]]]
            let output = try StockEffectParameters.resolve(spec, path: "effects/\(path)/effect.json")
            let pass = try XCTUnwrap((output["passes"] as? [Object])?.first)
            return try XCTUnwrap(pass["constantshadervalues"] as? Object)
        }
        XCTAssertEqual(try controls("motionblur", ["Accumulation rate": 0.3])["rate"] as? Double, 0.3)
        XCTAssertEqual(try controls("pulse", ["Pulse speed": 4])["speed"] as? Int, 4)
        XCTAssertEqual(try controls("lightshafts", ["colorstart": "1 0 0"])["colorastart"] as? String, "1 0 0")
        XCTAssertEqual(try controls("tint", ["Color": 1, "color": 2])["color"] as? Int, 2)
        XCTAssertEqual(try controls("workshop/42/tint", ["Color": 3])["Color"] as? Int, 3)
        XCTAssertEqual(try controls("tint", ["Unknown key": 4])["Unknown key"] as? Int, 4)
        XCTAssertThrowsError(try controls("scroll", ["Speed X": 0.5, "speed_x": 0.75]))
    }
}
