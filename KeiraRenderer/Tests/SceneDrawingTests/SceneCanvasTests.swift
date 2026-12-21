// SPDX-License-Identifier: MIT
import CoreImage
import Metal
import XCTest
@testable import SceneDrawing

final class SceneCanvasTests: XCTestCase {
    private let rect = CGRect(x: 0, y: 0, width: 16, height: 16)

    private func makeRenderer() throws -> SurfaceRenderer {
        guard MTLCreateSystemDefaultDevice()?.supportsFamily(.apple1) == true else {
            throw XCTSkip("Needs Apple GPU tile reads")
        }
        return try SurfaceRenderer()
    }

    private func samples(_ image: CIImage, _ renderer: SurfaceRenderer) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 16 * 16 * 4)
        renderer.context.render(image, toBitmap: &bytes, rowBytes: 64, bounds: rect,
                                format: .RGBA8, colorSpace: renderer.space)
        return bytes
    }

    func testOrderedCanvasHasCorrectPlacementAndDoesNotPublishACrop() throws {
        let renderer = try makeRenderer()
        let stream = renderer.stream
        let batch = try XCTUnwrap(renderer.canvas?.batch(renderer: renderer, bounds: rect, clear: Vector(0, 0, 1, 1)))
        let image = try renderer.renderFrame(consumingQueue: stream.queue) {
            let red = CIImage(color: .red).cropped(to: rect)
            let upload = try renderer.flatten(red, bounds: rect)
            let texture = try XCTUnwrap(renderer.texture(for: upload))
            var target = CIImage(color: .blue).cropped(to: rect)
            XCTAssertTrue(batch.append(texture, transform: .init(translationX: 4, y: 8), alpha: 0.5))
            try batch.flush(over: &target)
            let original = try XCTUnwrap(stream.texture(for: target))
            let crop = target.cropped(to: rect.insetBy(dx: 1, dy: 1))
            XCTAssertNil(stream.takeCanvas(crop))
            XCTAssertTrue(batch.append(texture, transform: .init(translationX: -12, y: 0)))
            try batch.flush(over: &target)
            XCTAssertTrue(stream.texture(for: target) === original)
            stream.finishCanvas(target)
            return target
        }
        try stream.synchronize()
        XCTAssertNotNil(stream.presentationTexture(for: image))
        XCTAssertNil(stream.presentationTexture(for: image.cropped(to: rect.insetBy(dx: 1, dy: 1))))
        let rgba = samples(image, renderer)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            // CI bitmap row zero is the top. Test in canvas coordinates.
            let offset = 4 * (x + 16 * (15 - y))
            return Array(rgba[offset..<(offset + 4)])
        }
        XCTAssertEqual(pixel(0, 8), [255, 0, 0, 255])
        XCTAssertEqual(pixel(6, 2), [0, 0, 255, 255])
        let mixed = pixel(10, 12)
        XCTAssertEqual(Int(mixed[0]), 128, accuracy: 1)
        XCTAssertEqual(Int(mixed[2]), 128, accuracy: 1)
        XCTAssertEqual(mixed[3], 255)
        try stream.frame { XCTAssertNil(stream.presentationTexture(for: image)) }
    }

    func testHalfLevelBudgetMatchesRegularLayerAndCacheTracksTint() throws {
        let renderer = try makeRenderer()
        let source = CIImage(color: .red).cropped(to: rect)
        let placement = CGAffineTransform(scaleX: 0.75, y: 0.75)
        let clip = rect.applying(placement)
        let regular = SceneLayerSampling()
        _ = regular.place(source, by: placement, croppedTo: clip)
        let metal = SceneLayerSampling()
        XCTAssertTrue(metal.reserveHalfLevel(rect.size, clip: clip, fractional: true))
        XCTAssertEqual(regular.available, metal.available)
        let cache = PlacedArtwork()
        _ = try cache.place(source, index: 0, transform: placement, source: source, renderer: renderer)
        let darker = source.tint(.white * 0.5, alpha: 0.25)
        let changed = try cache.place(darker, index: 0, transform: placement, source: source,
                                      renderer: renderer, modulation: Vector(0.5, 0.5, 0.5, 0.25))
        XCTAssertTrue(changed === darker)
        let filtered = try cache.place(darker, index: 0, transform: placement, source: source,
                                       renderer: renderer, filtered: true)
        XCTAssertTrue(filtered === darker)
    }

    func testDirectWarpRetainsHighlightRange() throws {
        let renderer = try makeRenderer()
        let source = CIImage(color: .white).cropped(to: rect)
        let bright = source.tint(Vector(repeating: 2), alpha: 1)
        var uniforms = [SIMD4<Float>](repeating: .zero, count: 12)
        uniforms[0].x = Float(SurfaceEffect.Kind.shake.rawValue)
        let frame = try renderer.renderFrame {
            try renderer.apply([bright, nil, nil, nil], uniforms: uniforms, target: rect,
                               artwork: source, sourceTint: Vector(repeating: 2), normalized: true)
        }
        var rgba = [Float](repeating: 0, count: 4)
        renderer.context.render(frame, toBitmap: &rgba, rowBytes: 16,
                                bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                format: .RGBAf, colorSpace: renderer.space)
        XCTAssertEqual(rgba[0], 2, accuracy: 0.01)
    }

    func testReusedStorageOnlyDiscountsAnOrderedHit() throws {
        let stream = try makeRenderer().stream
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 16, height: 16, mipmapped: false)
        spec.storageMode = .private
        spec.usage = [.renderTarget, .shaderRead]
        var credit = 0
        let first = try stream.frame(consumingQueue: stream.queue) {
            try XCTUnwrap(stream.temporary(spec, reusing: &credit))
        }
        XCTAssertEqual(credit, 0)
        try stream.frame {
            XCTAssertFalse(stream.temporary(spec, reusing: &credit) === first)
        }
        XCTAssertEqual(credit, 0)
        try stream.frame(consumingQueue: stream.queue) {
            XCTAssertTrue(stream.temporary(spec, reusing: &credit) === first)
            XCTAssertFalse(stream.temporary(spec, reusing: &credit) === first)
        }
        XCTAssertEqual(credit, 256)
    }
}
