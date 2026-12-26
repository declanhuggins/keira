// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class ScreenBlurTests: XCTestCase {
    func testFullscreenPreciseBlurUsesOutputPixelsAcrossProjectionSizes() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("models/util"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let rgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bounds = CGRect(x: 0, y: 0, width: 128, height: 64)
        let edge = CIImage(color: .white).cropped(to: CGRect(x: 64, y: 0, width: 64, height: 64))
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        try context.writePNGRepresentation(of: edge, to: root.appendingPathComponent("edge.png"),
                                           format: .RGBA8, colorSpace: rgb)
        let screen = "models/util/fullscreenlayer.json"
        let material: Object = ["passes": [["shader": "passthrough", "textures": ["_rt_FullFrameBuffer"]]]]
        try JSONSerialization.data(withJSONObject: material).write(to: root.appendingPathComponent("screen.json"))
        let model: Object = ["material": "screen.json", "fullscreen": true, "passthrough": true]
        try JSONSerialization.data(withJSONObject: model).write(to: root.appendingPathComponent(screen))
        let passes: [Object] = [
            ["constantshadervalues": ["scale": "1 1"]],
            ["constantshadervalues": ["scale": "1 1"], "combos": ["VERTICAL": 1]]
        ]
        let blur: Object = ["file": "effects/blurprecise/effect.json", "passes": passes]
        let filter: Object = ["image": screen, "effects": [blur]]
        for width in [128, 256, 64] {
            let general: Object = ["orthogonalprojection": ["width": width, "height": width / 2]]
            let art: Object = ["image": "edge.png", "size": "\(width) \(width / 2)"]
            let scene: Object = ["general": general, "objects": [art, filter]]
            let url = root.appendingPathComponent("scene.json")
            try JSONSerialization.data(withJSONObject: scene).write(to: url)
            let graph = try SceneComposition(archive: SceneArchive(manifestURL: url))
            let frame = try graph.frame(at: 0, size: bounds.size, pointer: nil)
            var pixels = [UInt8](repeating: 0, count: 16)
            context.render(frame, toBitmap: &pixels, rowBytes: 16,
                           bounds: CGRect(x: 60, y: 32, width: 4, height: 1), format: .RGBA8, colorSpace: rgb)
            XCTAssertEqual(Int(pixels[0]), 10, accuracy: 2, "Projection width \(width)")
            XCTAssertEqual(Int(pixels[8]), 58, accuracy: 2, "Projection width \(width)")
        }
    }
}
