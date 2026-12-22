// SPDX-License-Identifier: MIT
import CoreImage
import Metal
import XCTest
@testable import SceneDrawing

final class SceneCommandTests: XCTestCase {
    private let box = CGRect(x: 0, y: 0, width: 32, height: 16)
    private let context = CIContext(options: [.cacheIntermediates: false])

    private func renderer() throws -> SurfaceRenderer {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal required") }
        return try SurfaceRenderer()
    }

    private func pixel(_ image: CIImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4,
                       bounds: CGRect(origin: image.extent.origin, size: CGSize(width: 1, height: 1)),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }

    private func copy(_ input: CIImage, on renderer: SurfaceRenderer, owner: CIImage? = nil,
                      mask: CIImage? = nil) throws -> CIImage {
        var uniforms = [SIMD4<Float>](repeating: .zero, count: 12)
        uniforms[0] = SIMD4(Float(SurfaceEffect.Kind.paint.rawValue), 0, 1, mask == nil ? 0 : 1)
        uniforms[2].x = 1
        uniforms[4].y = 1
        return try renderer.apply([input, mask, nil, nil], uniforms: uniforms, immutableMaps: 1, artwork: owner)
    }

    func testStaticUploadsDistinguishOwnerSizeAndUncachedFrames() throws {
        let renderer = try renderer()
        let black = CIImage(color: .black).cropped(to: box)
        let white = CIImage(color: .white).cropped(to: box)
        _ = try copy(white, on: renderer, owner: white)
        let one = renderer.cachedSourceBytes
        XCTAssertGreaterThan(one, 0)
        _ = try copy(black, on: renderer, owner: black)
        let both = renderer.cachedSourceBytes
        XCTAssertGreaterThan(both, one)
        XCTAssertEqual(pixel(try copy(white, on: renderer, owner: white)), [255, 255, 255, 255])
        XCTAssertEqual(pixel(try copy(black, on: renderer)), [0, 0, 0, 255])
        XCTAssertEqual(renderer.cachedSourceBytes, both)
        let smaller = white.transformed(by: .init(scaleX: 0.5, y: 0.5))
        _ = try copy(smaller, on: renderer, owner: white)
        XCTAssertGreaterThan(renderer.cachedSourceBytes, both)
    }

    func testCoverageUsesRedAndCheckpointPreservesOrdering() throws {
        let renderer = try renderer()
        let white = CIImage(color: .white).cropped(to: box)
        let red = CIImage(color: .red).cropped(to: box)
        let green = CIImage(color: .green).cropped(to: box)
        let output = try renderer.renderFrame {
            let first = try copy(white, on: renderer, mask: red)
            let second = try copy(white, on: renderer, mask: green)
            return try renderer.flatten(second.composited(over: first), bounds: box)
        }
        XCTAssertEqual(pixel(output), [255, 255, 255, 255])
        XCTAssertEqual(pixel(try copy(white, on: renderer, mask: green))[3], 0)
    }

    func testOrderedReuseDoesNotOverwriteSavedFramesOrOtherPasses() throws {
        let renderer = try renderer()
        let stream = renderer.stream
        let white = CIImage(color: .white).cropped(to: box)
        let black = CIImage(color: .black).cropped(to: box)
        let saved = try renderer.renderFrame { try copy(white, on: renderer) }
        XCTAssertEqual(stream.scratchBytes, 0)
        let ordered = try renderer.renderFrame(consumingQueue: stream.queue) {
            let first = try copy(white, on: renderer)
            _ = try copy(black, on: renderer)
            return first
        }
        let bytes = stream.scratchBytes
        XCTAssertGreaterThan(bytes, 0)
        try stream.synchronize()
        XCTAssertEqual(pixel(ordered), [255, 255, 255, 255])
        _ = try renderer.renderFrame(consumingQueue: stream.queue) { try copy(black, on: renderer) }
        XCTAssertEqual(stream.scratchBytes, bytes)
        try stream.synchronize()
        XCTAssertEqual(pixel(saved), [255, 255, 255, 255])
    }

    func testAbandonedEncodersCannotPublishUninitializedUploads() throws {
        let renderer = try renderer()
        let white = CIImage(color: .white).cropped(to: box)
        XCTAssertThrowsError(try renderer.renderFrame {
            _ = try copy(white, on: renderer, owner: white)
            throw SceneDrawingError.invalid("rejected later pass")
        })
        XCTAssertFalse(renderer.stream.active)
        XCTAssertEqual(pixel(try copy(white, on: renderer, owner: white)), [255, 255, 255, 255])
    }

    func testRetryDiscardsAlreadyCommittedFittedUploads() throws {
        let renderer = try renderer()
        let art = CIImage(color: .red).cropped(to: box)
        let original = try XCTUnwrap(renderer.originalTexture(for: art))
        XCTAssertTrue(try renderer.originalTexture(for: art) === original)
        renderer.stream.discardOversizedScratch()
        XCTAssertFalse(try renderer.originalTexture(for: art) === original)
    }

    func testLinearPlaneKeepsMipAlignmentAndBottomOrigin() throws {
        let cache = PlacedArtwork()
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8,
                                             bytesPerRow: 256, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 21, y: 9, width: 4, height: 6))
        let art = CIImage(cgImage: try XCTUnwrap(canvas.makeImage()))
        let projected = CGSize(width: 48, height: 36)
        let result = try XCTUnwrap(cache.linearPlane(art, index: 2, projected: projected))
        XCTAssertEqual(result.image.extent, CGRect(x: 0, y: 0, width: 14, height: 16))
        let uv = try XCTUnwrap(result.uv)
        XCTAssertEqual(uv.x * 21 / 64 + uv.z, 5.0 / 14, accuracy: 0.0001)
        XCTAssertEqual(uv.y * 9 / 48 + uv.w, 5.0 / 16, accuracy: 0.0001)
        XCTAssertTrue(cache.linearPlane(art, index: 2, projected: projected)?.image === result.image)
        XCTAssertNil(cache.linearPlane(art, index: 2, projected: CGSize(width: 31, height: 24)))
    }

    func testScrollingPlaneRetainsTheOppositeEdgeAndLogicalPeriod() throws {
        let renderer = try renderer()
        let cache = PlacedArtwork()
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8,
                                             bytesPerRow: 256, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 12, width: 4, height: 6))
        let art = CIImage(cgImage: try XCTUnwrap(canvas.makeImage()))
        let texture = try XCTUnwrap(cache.plane(art, index: 3, projected: art.extent.size,
                                                renderer: renderer, scroll: true))
        XCTAssertEqual(texture.width, 64)
        XCTAssertEqual(texture.height, 14)
        XCTAssertEqual(cache.planeBounds(at: 3), art.extent)
        let uv = try XCTUnwrap(cache.planeUV(at: 3))
        XCTAssertEqual(uv.x, 1)
        XCTAssertEqual(uv.y * 12 / 48 + uv.w, 4.0 / 14, accuracy: 0.0001)
        cache.preparePlanes(for: art.extent.size)
        XCTAssertNil(cache.planeUV(at: 3))
    }

    func testWideShakeAndFlowSampleTheSameColumnsAtBothEdgesAndCenter() throws {
        let renderer = try renderer()
        let bounds = CGRect(x: 0, y: 0, width: 256, height: 8)
        let white = CIImage(color: .white).cropped(to: bounds)
        var input = CIImage(color: .black).cropped(to: bounds)
        for x in stride(from: 0, to: 250, by: 11) {
            let stripe = CGRect(x: x, y: 0, width: 5, height: 8)
            input = white.cropped(to: stripe).composited(over: input)
        }
        var shake = [SIMD4<Float>](repeating: .zero, count: 12)
        shake[0] = SIMD4(Float(SurfaceEffect.Kind.shake.rawValue), 1, 1, 1)
        shake[1].x = 1
        shake[2].x = 0.1
        shake[3] = SIMD4(1, 1, 0, 0)
        shake[4].y = 1
        var flow = [SIMD4<Float>](repeating: .zero, count: 12)
        flow[0] = SIMD4(Float(SurfaceEffect.Kind.waterflow.rawValue), 1, 1, 1)
        flow[2].x = 1
        flow[5] = SIMD4(-0.48, 0.48, 0.3, 0)
        func draw(_ region: CGRect?) throws -> CIImage {
            try renderer.renderFrame {
                let shifted = try renderer.apply([input, white, nil, nil], uniforms: shake,
                                                 visiblePlane: region?.insetBy(dx: -0.051, dy: -0.051))
                let output = try renderer.apply([shifted, white, nil, nil], uniforms: flow, visiblePlane: region)
                XCTAssertEqual(output.extent, bounds)
                if let region {
                    let uv = try XCTUnwrap(renderer.stripUV(for: output))
                    XCTAssertEqual(renderer.texture(for: output)?.width, 73)
                    let center = Float(region.midX) * uv.x + uv.z
                    XCTAssertTrue((0...1).contains(center))
                } else {
                    XCTAssertNil(renderer.stripUV(for: output))
                }
                return output
            }
        }
        func samples(_ image: CIImage, x: Int) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 256)
            context.render(image, toBitmap: &bytes, rowBytes: 256, bounds: CGRect(x: x, y: 4, width: 64, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return bytes
        }
        let reference = try draw(nil)
        for x in [0, 89, 192] {
            let strip = try draw(CGRect(x: CGFloat(x) / 256, y: 0, width: 0.25, height: 1))
            let pairs = zip(samples(reference, x: x), samples(strip, x: x))
            XCTAssertLessThanOrEqual(pairs.map { abs(Int($0) - Int($1)) }.max() ?? 256, 1)
        }
    }

    func testSubpixelGaussianMatchesPairedTapsAndCompositesOnce() throws {
        let renderer = try renderer()
        let black = CIImage(color: .black).cropped(to: box)
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        let input = white.composited(over: black)
        func edge(_ image: CIImage) -> Double {
            Double(pixel(image.cropped(to: CGRect(x: 16, y: 8, width: 1, height: 1)))[0])
        }
        let sigma = 2.0, step = 0.125
        let weights = (1...6).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let expected = zip(1...6, weights).reduce(0.0) { $0 + Double($1.0) * step * $1.1 } / (1 + 2 * weights.reduce(0, +))
        let output = try renderer.renderFrame(consumingQueue: renderer.stream.queue) {
            let canvas = try renderer.flatten(input, bounds: box, asCanvas: true)
            let result = try renderer.blur(canvas, sigma: sigma, mask: nil, time: 0,
                                           spacing: CGSize(width: step, height: step), composite: true)
            XCTAssertNotNil(renderer.stream.texture(for: result))
            return result
        }
        try renderer.stream.synchronize()
        XCTAssertEqual(edge(output), 255 * expected, accuracy: 2)
    }

    func testMovingPlaneReusesFittedArtworkAndRefitsOnViewportRetry() throws {
        let renderer = try renderer()
        let cache = PlacedArtwork()
        let white = CIImage(color: .white).cropped(to: box)
        cache.preparePlanes(for: box.size)
        let projected = CGSize(width: 14.5, height: 8)
        func texture(_ size: CGSize) throws -> MTLTexture? {
            try cache.plane(white, index: 3, projected: size, renderer: renderer)
        }
        let first = try XCTUnwrap(texture(projected))
        XCTAssertEqual(first.width, 15)
        XCTAssertEqual(first.height, 8)
        XCTAssertTrue(try texture(projected) === first)
        XCTAssertNil(try texture(box.size))
        XCTAssertNil(try texture(.zero))
        cache.preparePlanes(for: projected)
        XCTAssertEqual(cache.bytes, 0)
        let second = try XCTUnwrap(texture(CGSize(width: 80, height: 40)))
        XCTAssertEqual(second.width, 32)
        XCTAssertEqual(second.height, 16)
        XCTAssertFalse(second === first)
        let image = try XCTUnwrap(CIImage(mtlTexture: second, options: [.colorSpace: renderer.space]))
        XCTAssertEqual(pixel(image), [255, 255, 255, 255])
    }

    func testPlacedArtworkRetainsOriginAndRejectsChangedPlacement() throws {
        let renderer = try renderer()
        let cache = PlacedArtwork()
        let shifted = box.offsetBy(dx: 7, dy: 9)
        let white = CIImage(color: .white).cropped(to: shifted)
        let black = CIImage(color: .black).cropped(to: shifted)
        let first = try cache.place(white, index: 0, transform: .identity, source: white, renderer: renderer)
        XCTAssertEqual(first.extent, shifted)
        XCTAssertEqual(pixel(first), [255, 255, 255, 255])
        XCTAssertGreaterThan(cache.bytes, 0)
        let moved = try cache.place(black, index: 0, transform: .init(translationX: 1, y: 0),
                                    source: white, renderer: renderer)
        XCTAssertTrue(moved === black)
    }

    func testFilmGrainHonorsExponentAndCoverageInStandaloneAndFusedPasses() throws {
        let renderer = try renderer()
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: box)
        let signal = CIImage(color: CIColor(red: 0.75, green: 0.75, blue: 0.75)).cropped(to: box)
        let black = CIImage(color: .black).cropped(to: box)
        func sample(_ power: Float, fused: Bool, masked: Bool = false, blend: Float = 12) throws -> UInt8 {
            var uniforms = [SIMD4<Float>](repeating: .zero, count: fused ? 24 : 12)
            uniforms[0] = SIMD4(Float(SurfaceEffect.Kind.filmgrain.rawValue), 0, 1, masked ? 3 : 2)
            uniforms[2].x = 1
            uniforms[3].x = 10
            uniforms[4].x = power
            uniforms[5].x = 1
            uniforms[6].x = blend
            var inputs: [CIImage?] = [gray, masked ? black : nil, signal, nil]
            if fused {
                uniforms[12].x = Float(SurfaceEffect.Kind.iris.rawValue)
                inputs.append(contentsOf: [nil, nil, nil])
            }
            return pixel(try renderer.apply(inputs, uniforms: uniforms))[0]
        }
        let original = pixel(gray)[0]
        let bright = try sample(0.5, fused: false)
        XCTAssertGreaterThan(bright, try sample(5, fused: false))
        // Two 0.75 fields at exponent 0.5 produce 0.75. Soft light
        // brings mid-gray halfway toward sqrt(0.5). Multiply takes it to 0.375.
        XCTAssertEqual(Int(bright), 154, accuracy: 2)
        XCTAssertEqual(Int(try sample(0.5, fused: true, blend: 2)), 96, accuracy: 2)
        XCTAssertEqual(Int(try sample(5, fused: true)), 71, accuracy: 2)
        XCTAssertEqual(try sample(0.5, fused: true), bright)
        XCTAssertEqual(try sample(0.5, fused: false, masked: true), original)
    }
}
