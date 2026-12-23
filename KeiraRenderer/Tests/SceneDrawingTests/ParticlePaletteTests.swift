// SPDX-License-Identifier: MIT

import CoreImage
import XCTest
@testable import SceneDrawing

final class ParticlePaletteTests: XCTestCase {
    func testPaletteAndDepthModes() {
        let red = Vector(1, 0, 0, 1), blue = Vector(0, 0, 1, 1)
        let local = MoteProgram(first: red, second: blue, worldBlur: false)
        let sample = local.shade(red: 0.25, z: 0, depth: SIMD2(250, 1))
        XCTAssertEqual(sample.tint, Vector(0.75, 0, 0.25, 1))
        XCTAssertEqual(sample.edges, SIMD2(0.2, 0.7))
        let world = MoteProgram(first: red, second: blue, worldBlur: true)
        XCTAssertEqual(world.shade(red: 0, z: 0, depth: SIMD2(250, 1)).edges, SIMD2(0, 1))
        XCTAssertEqual(world.shade(red: 1, z: -125, depth: SIMD2(250, 2)).edges, SIMD2(0.4375, 0.5625))
        XCTAssertEqual(world.shade(red: 1, z: -250, depth: SIMD2(250, 2)).edges, SIMD2(0.5, 0.5))
    }

    func testRedChannelCoverageAndOrdinarySpriteShareOneBatch() throws {
        let pass = try SpritePass()
        let view = CGRect(x: 0, y: 0, width: 3, height: 1)
        let canvas = CIImage(color: .black).cropped(to: view)
        let source = CIImage(color: CIColor(red: 0.5, green: 0, blue: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let batch = pass.batch(view, over: canvas, normalMap: nil, refraction: nil, budget: ParticleFrameBudget())
        let add = try Blend("additive")
        let tint = Vector(0, 1, 0, 1)
        try batch.appendMote(source, .identity, tint, 0.5, add, SIMD2(0, 1))
        try batch.appendMote(source, .init(translationX: 1, y: 0), tint, 0.5, add, SIMD2(0.25, 0.25))
        try batch.append(source, .init(translationX: 2, y: 0), .white, 1, add)
        XCTAssertEqual(batch.runs.count, 1)
        let image = try pass.draw(batch, over: canvas, normalMap: nil, refraction: nil)
        var pixels = [UInt8](repeating: 0, count: 12)
        CIContext().render(image, toBitmap: &pixels, rowBytes: 12, bounds: view, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        for (actual, expected) in zip(pixels, [0, 32, 0, 255, 0, 128, 0, 255, 128, 0, 255, 255]) {
            XCTAssertEqual(Int(actual), expected, accuracy: 1)
        }
    }
}
