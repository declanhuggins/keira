// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class ProjectWaterTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    func testFullCompositionWaterTracksTheSceneAcrossFillAndParallax() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("models/util"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let project = "models/util/projectlayer.json"
        let material: Object = ["passes": [["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]]]
        try JSONSerialization.data(withJSONObject: material).write(to: directory.appendingPathComponent(project))
        let rgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let size = CGSize(width: 240, height: 120)
        func texture(_ name: String, _ pixel: (Int, Int) -> [UInt8]) throws {
            var bytes = Data()
            for y in 0..<120 {
                for x in 0..<240 { bytes.append(contentsOf: pixel(x, y)) }
            }
            let image = CIImage(bitmapData: bytes, bytesPerRow: 240 * 4, size: size, format: .RGBA8, colorSpace: rgb)
            try context.writePNGRepresentation(of: image, to: directory.appendingPathComponent(name),
                                                format: .RGBA8, colorSpace: rgb)
        }
        try texture("art.png") { x, y in [UInt8(x % 22 * 10), UInt8(y % 20 * 10), 110, 255] }
        try texture("mask.png") { x, y in [x < 90 || y > 80 ? 0 : 255, 0, 0, 255] }
        try texture("normal.png") { x, y in [UInt8(x), UInt8(y * 2), 255, 255] }

        let wave: Object = ["file": "effects/waterwaves/effect.json", "passes": [[
            "textures": [NSNull(), "mask.png"],
            "constantshadervalues": ["strength": 0.08, "direction": 0.7, "scale": 12, "speed": 1]
        ]]]
        let ripple: Object = ["file": "effects/waterripple/effect.json", "passes": [[
            "textures": [NSNull(), NSNull(), "normal.png"],
            "constantshadervalues": ["ripplestrength": 0.12]
        ]]]
        let backdrop: Object = ["image": "art.png", "size": "240 120", "parallaxDepth": "1 1"]
        let general: Object = ["orthogonalprojection": ["width": 240, "height": 120], "cameraparallax": true,
                               "cameraparallaxamount": 0.1, "cameraparallaxmouseinfluence": 0.9]
        func render(_ effects: [Object], _ target: CGSize) throws -> [UInt8] {
            let water: Object = ["image": project, "size": "240 120", "parallaxDepth": "0 0", "effects": effects]
            let json: Object = ["general": general, "objects": [backdrop, water]]
            let path = directory.appendingPathComponent("scene.json")
            try JSONSerialization.data(withJSONObject: json).write(to: path)
            let graph = try SceneComposition(archive: SceneArchive(manifestURL: path))
            // Compare an interior rectangle so displaced pixels sample inside both viewports.
            let bounds = CGRect(x: (target.width - 140) / 2, y: (target.height - 64) / 2, width: 140, height: 64)
            var samples = [UInt8]()
            for x in [0.2, 0.8] {
                let frame = try graph.frame(at: 1, size: target, pointer: CGPoint(x: x, y: 1 - x))
                var pixels = [UInt8](repeating: 0, count: 140 * 64 * 4)
                context.render(frame, toBitmap: &pixels, rowBytes: 140 * 4, bounds: bounds, format: .RGBA8, colorSpace: rgb)
                samples += pixels
            }
            return samples
        }
        func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
        }

        let base = try render([], size)
        XCTAssertNotEqual(base.prefix(base.count / 2), base.suffix(base.count / 2))
        for effects in [[wave], [ripple], [wave, ripple]] {
            let full = try render(effects, size)
            XCTAssertGreaterThan(difference(base, full), 1)
            for crop in [CGSize(width: 184, height: 120), CGSize(width: 240, height: 96)] {
                XCTAssertLessThan(try difference(full, render(effects, crop)), 0.1)
            }
        }
    }
}
