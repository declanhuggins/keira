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

    func testSpriteTargetReuseDistinguishesAbsentAndZeroRefraction() throws {
        let renderer = try makeRenderer()
        let stream = renderer.stream
        let pass = try SpritePass(stream: stream)
        let sprite = CIImage(color: .white).cropped(to: rect)
        for gain: Double? in [nil, 0] {
            _ = try renderer.renderFrame(consumingQueue: stream.queue) {
                let canvas = try renderer.flatten(CIImage(color: .red).cropped(to: rect), bounds: rect, asCanvas: true)
                let input = try XCTUnwrap(stream.texture(for: canvas))
                let batch = pass.batch(rect, over: canvas, normalMap: nil, refraction: gain, budget: ParticleFrameBudget())
                try batch.append(sprite, .identity, .white, 1, .normal)
                let result = try pass.draw(batch, over: canvas, normalMap: nil, refraction: gain)
                // A zero-displacement refractive material still reads backdrop color.
                let output = try XCTUnwrap(stream.texture(for: result))
                XCTAssertEqual(input === output, gain == nil)
                stream.finishCanvas(result)
                return result
            }
            try stream.synchronize()
        }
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

    func testFittedEffectKeepsThinLinesWithoutChangingCutoutCoverage() throws {
        let renderer = try makeRenderer()
        func row(_ background: CIColor, fitted: Bool) throws -> [UInt8] {
            let stream = renderer.stream
            let batch = try XCTUnwrap(renderer.canvas?.batch(renderer: renderer, bounds: rect, clear: .zero))
            let result = try renderer.renderFrame(consumingQueue: stream.queue) {
                let stripe = CIImage(color: .white).cropped(to: CGRect(x: 8, y: 0, width: 1, height: 16))
                let art = stripe.composited(over: CIImage(color: background).cropped(to: rect))
                let image = try renderer.flatten(art, bounds: rect)
                let texture = try XCTUnwrap(renderer.texture(for: image))
                let placement = CGAffineTransform(translationX: 0.5, y: 0)
                XCTAssertTrue(batch.append(texture, transform: placement, fittedEffect: fitted))
                var canvas = CIImage(color: .clear).cropped(to: rect)
                try batch.flush(over: &canvas)
                return canvas
            }
            return samples(result, renderer)
        }
        let original = try row(.black, fitted: false)
        let fitted = try row(.black, fitted: true)
        for x in [8, 9] {
            let offset = (8 * 16 + x) * 4
            XCTAssertGreaterThan(fitted[offset], original[offset])
            XCTAssertEqual(fitted[offset + 3], 255)
        }
        XCTAssertEqual(try row(.clear, fitted: true), try row(.clear, fitted: false))
    }

    func testFittedEffectCompressedHorizontallyKeepsVerticalDetail() throws {
        let renderer = try makeRenderer()
        let batch = try XCTUnwrap(renderer.canvas?.batch(renderer: renderer, bounds: rect, clear: .zero))
        let result = try renderer.renderFrame(consumingQueue: renderer.stream.queue) {
            let stripe = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 7, width: 16, height: 2))
            let art = stripe.composited(over: CIImage(color: .black).cropped(to: rect))
            let image = try renderer.flatten(art, bounds: rect)
            let texture = try XCTUnwrap(renderer.texture(for: image))
            let placement = CGAffineTransform(translationX: 3.25, y: 0).scaledBy(x: 0.5625, y: 1)
            XCTAssertTrue(batch.append(texture, transform: placement, footprint: 16.0 / 9,
                                       sampling: SceneLayerSampling(), clip: rect, fittedEffect: true))
            var canvas = CIImage(color: .clear).cropped(to: rect)
            try batch.flush(over: &canvas)
            return canvas
        }
        let pixels = samples(result, renderer)
        XCTAssertEqual(pixels[(7 * 16 + 8) * 4], 255)
        XCTAssertEqual(pixels[(8 * 16 + 8) * 4], 255)
        XCTAssertEqual(pixels[(6 * 16 + 8) * 4], 0)
        XCTAssertEqual(pixels[(9 * 16 + 8) * 4], 0)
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

extension SceneCanvasTests {
    func testAReplacedCaptionCannotReuseTheOldMipsOrTint() throws {
        let renderer = try makeRenderer()
        let cache = PlacedArtwork()
        let red = CIImage(color: .red).cropped(to: rect)
        let blue = CIImage(color: .blue).cropped(to: rect)
        func moving(_ input: CIImage, _ color: Vector = .white) throws -> MTLTexture? {
            try cache.moving(input, source: input, index: 5, renderer: renderer,
                             modulation: color, byteSource: false, mipmapped: true)
        }
        let first = try XCTUnwrap(moving(red))
        XCTAssertTrue(try moving(red) === first)
        XCTAssertNil(try moving(red, .zero))
        let second = try XCTUnwrap(moving(blue))
        XCTAssertFalse(first === second)
        XCTAssertGreaterThan(second.mipmapLevelCount, 1)
        XCTAssertEqual(cache.bytes, second.allocatedSize)
        let batch = try XCTUnwrap(renderer.canvas?.batch(renderer: renderer, bounds: rect, clear: .zero))
        let output = try renderer.renderFrame {
            var canvas = CIImage(color: .black).cropped(to: rect)
            XCTAssertTrue(batch.append(second, transform: .init(scaleX: 0.25, y: 0.25),
                                       footprint: 4, sampling: SceneLayerSampling(), clip: rect))
            let overlay = CIImage(color: .red).cropped(to: CGRect(x: 7, y: 5, width: 3, height: 2))
            XCTAssertTrue(try batch.appendOverlay(overlay, blend: .normal, mode: nil))
            try batch.flush(over: &canvas)
            return canvas
        }
        let bytes = samples(output, renderer)
        XCTAssertEqual(bytes[(15 * 16 + 1) * 4 + 2], 255)
        XCTAssertEqual(bytes[(10 * 16 + 7) * 4], 255)
        XCTAssertEqual(bytes[(10 * 16 + 6) * 4], 0)
    }

    func testMaskedMetalBlurPreservesOriginalAndMatchesGaussian() throws {
        let renderer = try makeRenderer()
        let left = CGRect(x: 0, y: 0, width: 8, height: 16)
        let input = CIImage(color: .white).cropped(to: left).composited(over: CIImage(color: .black).cropped(to: rect))
        let matte = CIImage(color: .green).cropped(to: left).composited(over: CIImage(color: .red).cropped(to: rect))
        let result = try renderer.renderFrame {
            let uploaded = try renderer.flatten(input, bounds: rect, asCanvas: true)
            return try renderer.blur(uploaded, sigma: 1.5, mask: Texture(matte), time: 0)
        }
        let expected = input.clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: rect)
        let actual = samples(result, renderer), reference = samples(expected, renderer)
        for x in 0..<16 {
            let i = (8 * 16 + x) * 4
            if x < 8 { XCTAssertEqual(actual[i], 255) }
            else { XCTAssertEqual(Int(actual[i]), Int(reference[i]), accuracy: 3) }
        }
    }

    func testNitroScreenPreservesSilhouetteAndUsesMask() throws {
        let renderer = try makeRenderer()
        let input = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.5)).cropped(to: rect)
        let white = CIImage(color: .white).cropped(to: rect)
        let black = CIImage(color: .black).cropped(to: rect)
        let frame = WorkshopFrame(rect: rect, values: [:], time: 1, pointer: .zero)
        func render(_ mask: CIImage?, write: Bool = false) throws -> [UInt8] {
            let image = try renderer.renderFrame {
                try renderer.nitro(input, noise: white, mask: mask.map(Texture.init), frame: frame, writeAlpha: write)
            }
            return Array(samples(image, renderer).prefix(4))
        }
        XCTAssertEqual(try render(black), [0, 0, 0, 128])
        XCTAssertEqual(try render(nil), [128, 128, 128, 128])
        XCTAssertEqual(try render(white, write: true), [255, 255, 255, 255])
    }

    func testStockNitroLeavesBothSidesOfTheThresholdBandUnchanged() throws {
        let renderer = try makeRenderer()
        let input = CIImage(color: CIColor(red: 0.5, green: 0, blue: 0, alpha: 0.5)).cropped(to: rect)
        let frame = WorkshopFrame(rect: rect, values: ["bounds": Vector(0.3, 0.25, 0, 0)],
                                  time: 1, pointer: .zero)
        for color in [CIColor.black, .white] {
            let image = try renderer.renderFrame {
                try renderer.nitro(input, noise: CIImage(color: color).cropped(to: rect), mask: nil,
                                   frame: frame, writeAlpha: false, blend: 22)
            }
            XCTAssertEqual(Array(samples(image, renderer).prefix(4)), [64, 0, 0, 128])
        }
    }
}

extension SceneCanvasTests {
    func testFusedSpatialSamplingMatchesSeparatePasses() throws {
        let renderer = try makeRenderer()
        let left = CGRect(x: 0, y: 0, width: 8, height: 16)
        let input = CIImage(color: .blue).cropped(to: left).composited(over: CIImage(color: .red).cropped(to: rect))
        let gray = CIImage(color: CIColor(red: 0.25, green: 0.75, blue: 0.5)).cropped(to: rect)
        let matte = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: rect)
        var shift = [SIMD4<Float>](repeating: .zero, count: 12)
        shift[0] = SIMD4(Float(SurfaceEffect.Kind.iris.rawValue), 0, 1, 0)
        shift[6].x = 1.0 / 16
        for kind in [SurfaceEffect.Kind.shake, .perspective, .waterflow, .paint] {
            var pass = [SIMD4<Float>](repeating: .zero, count: 12)
            pass[0] = SIMD4(Float(kind.rawValue), 0.25, 1, kind == .shake ? 7 : 3)
            pass[1].x = 0.5
            pass[2].x = 1
            pass[3].x = 1
            if kind == .perspective {
                SurfaceMotion.project([Vector(0, 0, 0, 0), Vector(0.9, 0, 0, 0),
                                       Vector(0.8, 1, 0, 0), Vector(0, 1, 0, 0)], into: &pass)
            }
            if kind == .paint { pass[4].y = 1 }
            let inputs: [CIImage?] = [input, gray, matte, kind == .shake ? matte : nil]
            let first = try renderer.apply(inputs, uniforms: pass)
            let separate = try renderer.apply([first, nil, nil, nil], uniforms: shift)
            let fused = try renderer.apply(inputs + [nil, nil, nil], uniforms: pass + shift)
            let diff = zip(samples(fused, renderer), samples(separate, renderer)).map { abs(Int($0) - Int($1)) }
            XCTAssertLessThanOrEqual(diff.max() ?? 0, 1, "Chain beginning with \(kind)")
        }
    }
}
