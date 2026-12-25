// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class IrisAndCoverageTests: XCTestCase {
    private let rect = CGRect(x: 0, y: 0, width: 256, height: 64)
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    private func resources() throws -> SceneResources {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let scene = root.appendingPathComponent("scene.json")
        try Data(#"{"objects":[]}"#.utf8).write(to: scene)
        return try SceneResources(SceneArchive(manifestURL: scene))
    }

    private func pixel(_ image: CIImage, x: Int = 128, y: Int = 32) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return pixel
    }

    func testIrisTranslatesWithoutTwistingAndSeeksExactly() throws {
        let source = CIImage(color: .white).cropped(to: CGRect(x: 128, y: 0, width: 128, height: 64))
            .composited(over: CIImage(color: .black).cropped(to: rect))
        let values: Object = ["speed": 1, "noiseamount": 2, "scale": "10 0", "rough": 1]
        let iris = try SurfaceEffect(kind: .iris, passes: [["constantshadervalues": values]],
                                     bindings: Bindings([:]), resources: resources())
        func edge(_ time: Double) throws -> [Int] {
            let image = try iris.apply(to: source, time: time, spectrum: [], pointer: .zero, previousLayers: [:])
            return [8, 32, 56].map { y in (114...142).first { pixel(image, x: $0, y: y)[0] > 127 } ?? -1 }
        }
        // At 256 pixels wide the opening offset is 2.15 pixels. The next
        // gaze, including the noise term, moves the edge by 5.83 pixels.
        XCTAssertEqual(try edge(0), [126, 126, 126])
        XCTAssertEqual(try edge(1), [122, 122, 122])
        XCTAssertEqual(try edge(0), [126, 126, 126])
    }

    func testTwirlUsesTopOriginAndGrowsWithDistanceInsideFeather() throws {
        let source = CIImage(color: .white).cropped(to: CGRect(x: 128, y: 0, width: 128, height: 64))
            .composited(over: CIImage(color: .black).cropped(to: rect))
        let values: Object = ["center": "0.5 0.25", "phase": 0.25, "size": 0.5, "amount": 0.8]
        let effect = try SurfaceEffect(kind: .twirl, passes: [["constantshadervalues": values]],
                                       bindings: Bindings([:]), resources: resources())
        func edges(_ time: Double) throws -> [Int] {
            let image = try effect.apply(to: source, time: time, spectrum: [], pointer: .zero, previousLayers: [:])
            return [48, 40, 32, 4].map { y in (112...144).first { pixel(image, x: $0, y: y)[0] > 127 } ?? -1 }
        }
        // The pivot is at y=48. A quarter turn of phase starts the
        // oscillation at full strength, with the outer rows untouched.
        XCTAssertEqual(try edges(0), [128, 129, 135, 128])
        XCTAssertEqual(try edges(.pi / 2), [128, 128, 128, 128])
        XCTAssertEqual(try edges(.pi), [128, 127, 121, 128])
    }

    func testAdditiveReflectionLimitsHighlightsBeforeApplyingOpacity() throws {
        let assets = try resources()
        let source = CIImage(color: CIColor(red: 0.8, green: 0.25, blue: 0)).cropped(to: rect)
        func reflected(_ alpha: Double, mode: Int) throws -> [UInt8] {
            let pass: Object = ["constantshadervalues": ["alpha": alpha], "combos": ["BLENDMODE": mode]]
            let effect = try SurfaceEffect(kind: .reflection, passes: [pass],
                                           bindings: Bindings([:]), resources: assets)
            return try pixel(effect.apply(to: source, time: 0, spectrum: [], pointer: .zero, previousLayers: [:]))
        }
        let base = try reflected(0, mode: 9)
        let full = try reflected(1, mode: 9)
        let faint = try reflected(0.25, mode: 9)
        XCTAssertEqual(full[0], 255)
        XCTAssertGreaterThan(faint[1], base[1])
        for channel in 0..<3 {
            XCTAssertEqual(Int(faint[channel]), (3 * Int(base[channel]) + Int(full[channel])) / 4, accuracy: 2)
        }
        XCTAssertEqual(try reflected(0.25, mode: 0), base)
    }

    func testWaveSamplesReflectionOnceWhenSubpixelOffsetsCancel() throws {
        let assets = try resources()
        let source = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 32, width: 256, height: 32))
            .composited(over: CIImage(color: .black).cropped(to: rect))
        let halfPixel = 0.5 / rect.height
        let pass: Object = ["constantshadervalues": ["offset": halfPixel], "combos": ["BLENDMODE": 0]]
        let reflection = try SurfaceEffect(kind: .reflection, passes: [pass],
                                            bindings: Bindings([:]), resources: assets)
        let values: Object = ["speed": 1, "direction": -Double.pi / 2, "scale": 0, "strength": sqrt(halfPixel)]
        let wave = try SurfaceEffect(kind: .waterwaves, passes: [["constantshadervalues": values]],
                                     bindings: Bindings([:]), resources: assets)
        let image = try reflection.apply(to: source, time: .pi / 2, spectrum: [], pointer: .zero,
                                          previousLayers: [:], following: [wave])
        XCTAssertEqual(pixel(image, y: 31)[0], 255)
        XCTAssertEqual(pixel(image, y: 32)[0], 0)
    }

    func testCausticsLightOnlyTheProjectedSurfaceAndPreserveItsMatte() throws {
        let assets = try resources()
        let source = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.25))
            .cropped(to: CGRect(x: 0, y: 0, width: 128, height: 64))
            .composited(over: CIImage(color: .clear).cropped(to: rect))
        func apply(brightness: Double, time: Double) throws -> [UInt8] {
            let values: Object = ["ui_editor_properties_brightness": brightness, "speed": 1,
                                  "point0": "0.25 0", "point1": "0.75 0", "point2": "0.75 1", "point3": "0.25 1"]
            let pass: Object = ["constantshadervalues": values, "combos": ["PERSPECTIVE": 1]]
            let caustics = try SurfaceEffect(kind: .watercaustics, passes: [pass],
                                             bindings: Bindings([:]), resources: assets)
            let image = try caustics.apply(to: source, time: time, spectrum: [], pointer: .zero, previousLayers: [:])
            var bytes = [UInt8](repeating: 0, count: 256 * 4)
            context.render(image, toBitmap: &bytes, rowBytes: bytes.count, bounds: CGRect(x: 0, y: 32, width: 256, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes
        }
        let idle = try apply(brightness: 0, time: 0)
        let lit = try apply(brightness: 1, time: 0)
        XCTAssertEqual(idle.prefix(64 * 4), lit.prefix(64 * 4))
        XCTAssertNotEqual(idle, lit)
        XCTAssertNotEqual(try apply(brightness: 1, time: 1), lit)
        for x in 0..<128 { XCTAssertEqual(Int(lit[4 * x + 3]), 64, accuracy: 1) }
        XCTAssertTrue(lit.suffix(128 * 4).allSatisfy { $0 == 0 })
    }

    func testColorEffectsPreserveTransparentAndTranslucentCoverageByDefault() throws {
        let assets = try resources()
        let overlay = CIImage(color: .blue).cropped(to: rect)
        for write in [false, true] {
            let flags: Object = write ? ["WRITEALPHA": 1] : [:]
            let pass: Object = ["textures": [NSNull(), "_rt_ImageLayerComposite_5_a"], "combos": flags]
            let blend = try SurfaceEffect(kind: .blend, passes: [pass], bindings: Bindings([:]), resources: assets)
            let nitro = try WorkshopFilter(name: "nitro", passes: [["combos": flags]],
                                           bindings: Bindings([:]), resources: assets)
            for alpha in [0.0, 0.25, 1.0] {
                let base = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: alpha)).cropped(to: rect)
                let paint = try blend.apply(to: base, time: 0, spectrum: [], pointer: .zero, previousLayers: [5: overlay])
                let flame = try nitro.apply(to: base, time: 0, pointer: .zero, spectrum: [], canvas: base)
                let expected = write ? 255 : Int((alpha * 255).rounded())
                XCTAssertEqual(Int(pixel(paint)[3]), expected, accuracy: 1)
                XCTAssertEqual(Int(pixel(paint)[2]), expected, accuracy: 1)
                XCTAssertEqual(Int(pixel(flame)[3]), expected, accuracy: 1)
            }
        }
    }
}
