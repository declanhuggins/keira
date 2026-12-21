// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneLightTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 128, height: 96)
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    private func render(_ kind: SurfaceEffect.Kind, _ input: CIImage, _ values: Object,
                        combos: Object = [:], textures: [Any] = []) throws -> CIImage {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let scene = root.appendingPathComponent("scene.json")
        try Data(#"{"objects":[]}"#.utf8).write(to: scene)
        if !textures.isEmpty {
            for (name, color) in [("black.png", CIColor.black), ("white.png", CIColor.white)] {
                try context.writePNGRepresentation(of: CIImage(color: color).cropped(to: bounds),
                                                   to: root.appendingPathComponent(name),
                                                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            }
        }
        let pass: Object = ["constantshadervalues": values, "combos": combos, "textures": textures]
        let effect = try SurfaceEffect(kind: kind, passes: [pass], bindings: Bindings([:]),
                                       resources: SceneResources(SceneArchive(manifestURL: scene)))
        return try effect.apply(to: input, time: 0, spectrum: [], pointer: .zero, previousLayers: [:])
    }

    private func pixel(_ image: CIImage, _ x: Int = 64, _ y: Int = 48) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return bytes
    }

    func testGodRayGatePreservesColorAndBlendsThroughCoverage() throws {
        let values: Object = ["raythreshold": 0.3, "rayintensity": 0.5, "raylength": 0, "noiseamount": 0]
        let input = CIImage(color: CIColor(red: 0, green: 0.5, blue: 0)).cropped(to: bounds)
        let lit = pixel(try render(.godrays, input, values))
        XCTAssertEqual(lit[0], 0)
        XCTAssertEqual(lit[2], 0)
        // Half intensity adds three quarters of the source color through
        // three quarters coverage, giving 128 * (1 + 0.75 * 0.75).
        XCTAssertEqual(Int(lit[1]), 200, accuracy: 2)
        let blue = CIImage(color: .blue).cropped(to: bounds)
        XCTAssertEqual(pixel(try render(.godrays, blue, values)), pixel(blue))
        XCTAssertEqual(pixel(try render(.godrays, input, values, textures: [NSNull(), "black.png"])), pixel(input))
    }

    func testGodRayNoiseUsesTheSuppliedField() throws {
        let input = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: bounds)
        let values: Object = ["raylength": 0, "rayintensity": 0.5, "noiseamount": 1, "noisesmoothness": 0.2]
        let blocked = try render(.godrays, input, values, textures: [NSNull(), NSNull(), "black.png"])
        let clear = try render(.godrays, input, values, textures: [NSNull(), NSNull(), "white.png"])
        XCTAssertEqual(pixel(blocked), pixel(input))
        XCTAssertEqual(Int(pixel(clear)[0]), 200, accuracy: 2)
    }

    func testGodRayDirectionAndCenterUseAuthorCoordinates() throws {
        let emitter = CIImage(color: .white).cropped(to: CGRect(x: 58, y: 42, width: 12, height: 12))
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        func cast(_ angle: Double?) throws -> CIImage {
            let values: Object = ["raylength": 0.9, "rayintensity": 1, "direction": angle ?? 0,
                                  "center": "0.5 0", "noiseamount": 0, "blurscale": "0 0"]
            return try render(.godrays, emitter, values, combos: ["CASTER": angle == nil ? 0 : 1])
        }
        let up = try cast(0), right = try cast(.pi / 2), fromTop = try cast(nil)
        XCTAssertGreaterThan(pixel(up, 64, 64)[0], 5)
        XCTAssertEqual(pixel(up, 64, 32)[0], 0)
        XCTAssertGreaterThan(pixel(right, 80, 48)[0], 5)
        XCTAssertEqual(pixel(right, 48, 48)[0], 0)
        XCTAssertGreaterThan(pixel(fromTop, 64, 32)[0], 5)
        XCTAssertEqual(pixel(fromTop, 64, 64)[0], 0)
    }

    func testShineOnTranslucentArtworkStaysInsideTheSourceMatte() throws {
        let color = CIColor(red: 1, green: 0, blue: 0, alpha: 0.25)
        let artwork = CIImage(color: color).cropped(to: CGRect(x: 16, y: 16, width: 80, height: 64))
            .composited(over: CIImage(color: .clear).cropped(to: bounds))
        let values: Object = ["color": "1 1 0", "raythreshold": 0, "raylength": 0, "noiseamount": 0]
        let lit = try render(.shine, artwork, values)
        XCTAssertEqual(pixel(lit)[3], pixel(artwork)[3])
        XCTAssertEqual(pixel(lit)[0], pixel(artwork)[0])
        XCTAssertGreaterThan(pixel(lit)[1], 0)
        XCTAssertEqual(pixel(lit, 96, 48), [0, 0, 0, 0])
    }

    func testLinearShaftSmoothnessSoftensTheLightBoundary() throws {
        let input = CIImage(color: .black).cropped(to: bounds)
        func strip(_ softness: Double) throws -> [UInt8] {
            let values: Object = ["rayscale": "0.4 0.1", "raysmoothness": softness,
                                  "rayfeather": "0.01 0.01", "rayspeed": 0]
            let image = try render(.shafts, input, values)
            var bytes = [UInt8](repeating: 0, count: 128 * 4)
            context.render(image, toBitmap: &bytes, rowBytes: 128 * 4,
                           bounds: CGRect(x: 0, y: 48, width: 128, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return (4..<124).map { bytes[$0 * 4] }
        }
        let sharp = try strip(0), smooth = try strip(1)
        func steepestEdge(_ row: [UInt8]) -> Int {
            zip(row, row.dropFirst()).map { abs(Int($0) - Int($1)) }.max() ?? 0
        }
        XCTAssertGreaterThan(steepestEdge(sharp), 80)
        XCTAssertLessThan(steepestEdge(smooth), 15)
        XCTAssertGreaterThan(smooth.max() ?? 0, 30)
    }
}
