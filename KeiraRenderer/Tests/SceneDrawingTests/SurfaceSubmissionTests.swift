// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class SurfaceSubmissionTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 32, height: 16)
    private let context = CIContext(options: [.cacheIntermediates: false])

    private func sample(_ image: CIImage, x: Int = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: 8, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }

    func testQueuedMasksKeepOrderAndDoNotCacheAnimatedInputs() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try SurfaceRenderer()
        let white = CIImage(color: .white).cropped(to: bounds)
        let black = CIImage(color: .black).cropped(to: bounds)
        var paint = [SIMD4<Float>](repeating: .zero, count: 12)
        paint[0] = SIMD4(Float(SurfaceEffect.Kind.paint.rawValue), 0, 1, 1)
        paint[2].x = 0.5
        paint[4].y = 1
        func coat(_ input: CIImage, _ mask: CIImage, fixed: Bool) throws -> CIImage {
            try renderer.apply([input, mask, nil, nil], uniforms: paint, immutableMaps: fixed ? 1 : 0)
        }
        let pair = try renderer.renderFrame {
            try coat(coat(white, white, fixed: true), white, fixed: true)
        }
        XCTAssertEqual(Int(sample(pair)[3]), 64, accuracy: 1)
        let bytes = renderer.cachedMapBytes
        XCTAssertGreaterThan(bytes, 0)
        let hidden = try renderer.renderFrame { try coat(white, black, fixed: false) }
        XCTAssertEqual(sample(hidden)[3], 0)
        XCTAssertThrowsError(try renderer.renderFrame {
            _ = try coat(white, white, fixed: true)
            throw SceneDrawingError.invalid("later layer")
        })
        let next = try renderer.renderFrame { try coat(white, white, fixed: true) }
        XCTAssertEqual(Int(sample(next)[3]), 128, accuracy: 1)
        XCTAssertEqual(renderer.cachedMapBytes, bytes)
    }

    func testFinalBlurPassUsesThirdSamplerToProtectSharpRegions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("scene.json")
        try Data(#"{"objects":[]}"#.utf8).write(to: url)
        let resources = try SceneResources(SceneArchive(manifestURL: url))
        let black = CIImage(color: .black).cropped(to: bounds)
        let white = CIImage(color: .white)
        let mask = white.cropped(to: CGRect(x: 16, y: 0, width: 16, height: 16)).composited(over: black)
        try context.writePNGRepresentation(of: mask, to: root.appendingPathComponent("mask.png"),
                                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let stripes = [8, 24].reduce(black) { image, x in
            white.cropped(to: CGRect(x: x, y: 0, width: 1, height: 16)).composited(over: image)
        }
        let first: Object = ["constantshadervalues": ["scale": "3 3"]]
        let last: Object = ["combos": ["ENABLEMASK": 1, "VERTICAL": 1],
                            "textures": [NSNull(), NSNull(), "mask.png"] as [Any]]
        let info: Object = ["file": "effects/blurprecise/effect.json", "passes": [first, last]]
        let blur = try XCTUnwrap(LayerEffect(info, bindings: Bindings([:]), resources: resources))
        let image = try blur.apply(to: stripes, time: 0, canvas: black)
        XCTAssertEqual(sample(image, x: 8)[0], 255)
        XCTAssertLessThan(sample(image, x: 24)[0], 180)
        let smaller = try blur.apply(to: stripes, time: 0, canvas: black, canvasScale: 0.25)
        XCTAssertEqual(sample(smaller, x: 8)[0], 255)
        XCTAssertGreaterThan(sample(smaller, x: 24)[0], sample(image, x: 24)[0])
        XCTAssertGreaterThan(sample(image, x: 25)[0], 0)
    }

    func testLocalScrollDoesNotMoveBackdropWhenBackgroundCopyIsDisabled() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let white = CIImage(color: .white).cropped(to: bounds)
        try context.writePNGRepresentation(of: white, to: root.appendingPathComponent("white.png"),
                                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let pass: Object = ["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]]).write(to: root.appendingPathComponent("group.json"))
        let base: Object = ["image": "white.png", "size": "16 16", "origin": "8 8"]
        let effect: Object = ["file": "effects/scroll/effect.json",
                              "passes": [["constantshadervalues": ["speedx": 0.5, "speedy": 0]]]]
        let local: Object = ["image": "group.json", "size": "32 16", "effects": [effect],
                             "copybackground": ["user": "copy", "value": false]]
        let general: Object = ["orthogonalprojection": ["width": 32, "height": 16], "clearcolor": "0 0 0"]
        let url = root.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: ["general": general, "objects": [base, local]]).write(to: url)
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: url))
        let frame = try scene.frame(at: 1, size: bounds.size, pointer: nil)
        XCTAssertEqual(sample(frame, x: 8)[0], 255)
        XCTAssertEqual(sample(frame, x: 24)[0], 0)
        try scene.update(properties: ["copy": "1"])
        let copied = try scene.frame(at: 1, size: bounds.size, pointer: nil)
        XCTAssertEqual(sample(copied, x: 8)[0], 0)
        XCTAssertEqual(sample(copied, x: 24)[0], 255)
    }
}
