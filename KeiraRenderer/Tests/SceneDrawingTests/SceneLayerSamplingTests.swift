// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import simd
import XCTest
@testable import SceneDrawing

final class SceneLayerSamplingTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    func testImageMeshDetailDependsOnProjectionAndFilterOrder() throws {
        let high = SceneSampling.standard
        let low = try XCTUnwrap(SceneSampling(tier: .low, maximumDimension: 2048, samples: 1))
        func filter(_ sampling: SceneSampling, fit: CGFloat = 0.5, stages: Int = 1, warp: Bool = true,
                    lit: Bool = false, perspective: Bool = true) -> SceneSampling.ImageMeshFilter? {
            sampling.imageMeshFilter(fitting: fit, stages: stages, warp: warp,
                                     illuminated: lit, perspective: perspective)
        }
        XCTAssertEqual(filter(high)?.detail, 2)
        XCTAssertEqual(filter(high, stages: 3, lit: true, perspective: false), .illuminatedWarp)
        XCTAssertEqual(filter(high, stages: 5, warp: false, perspective: false), .shadedPuppet)
        XCTAssertNil(filter(high, fit: 0.25))
        XCTAssertNil(filter(high, stages: 2))
        XCTAssertNil(filter(high, perspective: false))
        XCTAssertNil(filter(high, warp: false, lit: true))
        XCTAssertNil(filter(low))
    }

    func testMeshWarpRetainsSourceWithinTheSharedFrameBudget() throws {
        let sampling = SceneLayerSampling()
        let source = CGRect(x: 0, y: 0, width: 1601, height: 1101)
        let before = sampling.available
        let grid = try XCTUnwrap(sampling.reserveMeshWarp(source, fitX: 0.52, fitY: 0.52, scale: 0.78,
                                                          stages: 2, quality: .standard))
        XCTAssertEqual(grid, CGRect(x: 0, y: 0, width: 1249, height: 859))
        XCTAssertEqual(before - sampling.available, (1601 * 1101 - 1249 * 859) * 3)
        let left = sampling.available
        XCTAssertEqual(sampling.reserveMeshWarp(source, fitX: 0.7, fitY: 0.7, scale: 1,
                                                stages: 2, quality: .standard), source)
        XCTAssertEqual(sampling.available, left)
    }

    func testMeshWarpFallsBackWithoutSpendingScratch() throws {
        let sampling = SceneLayerSampling()
        let source = CGRect(x: 0, y: 0, width: 2048, height: 2048)
        let medium = try XCTUnwrap(SceneSampling(tier: .medium, maximumDimension: 4096, samples: 4))
        let before = sampling.available
        func grid(_ x: CGFloat, _ y: CGFloat, stages: Int = 1, quality: SceneSampling = .standard) -> CGRect? {
            sampling.reserveMeshWarp(source, fitX: x, fitY: y, scale: 0.5, stages: stages, quality: quality)
        }
        XCTAssertNil(grid(0.5, 0.49))
        XCTAssertNil(grid(0.49, 0.5))
        XCTAssertNil(grid(0.9, 0.9))
        XCTAssertNil(grid(0.5, 0.5, quality: medium))
        XCTAssertNil(grid(0.5, 0.5, stages: 3))
        XCTAssertEqual(sampling.available, before)
        XCTAssertNotNil(grid(0.5, 0.5))
        XCTAssertNil(grid(0.5, 0.5))
        XCTAssertEqual(sampling.available, before - (2048 * 2048 - 1024 * 1024) * 2)
    }

    func testDepthParallaxProjectsEachScreenDirectionIntoLayerUV() {
        let point = CGPoint(x: 0.625, y: 0.625)
        func project(_ transform: CGAffineTransform) -> CGPoint {
            SceneComposition.depthPointer(point, transform: transform, size: CGSize(width: 320, height: 180))
        }
        let offset = CGAffineTransform(translationX: 460, y: 220)
        XCTAssertEqual(project(offset.scaledBy(x: 2, y: 2)), point)
        XCTAssertEqual(project(offset.scaledBy(x: -3, y: 3)), CGPoint(x: 0.375, y: 0.625))
        XCTAssertEqual(project(offset.scaledBy(x: 0, y: 1)), point)

        // Values inferred from displacement at five constant depth levels.
        let rotated = project(offset.rotated(by: 0.4).scaledBy(x: 3, y: 3))
        XCTAssertEqual(rotated.x, 0.6287, accuracy: 0.001)
        XCTAssertEqual(rotated.y, 0.5469, accuracy: 0.001)
        let stretched = project(offset.rotated(by: 0.2).scaledBy(x: 3, y: 2))
        XCTAssertEqual(stretched.x, 0.619, accuracy: 0.001)
        XCTAssertEqual(stretched.y, 0.565, accuracy: 0.001)
    }

    func testZoomReusesFinerGridWithoutChangingTheGraphBudget() throws {
        let source = CGRect(x: 0, y: 0, width: 5000, height: 5000)
        func grid(_ zoom: Double) throws -> CGRect {
            let sampling = SceneLayerSampling()
            let side = ceil(zoom * 1800)
            let target = CGRect(x: 0, y: 0, width: side, height: side)
            let before = sampling.available
            let result = try XCTUnwrap(sampling.zoomDetail(source, target: target, scale: 0.36 * zoom,
                                                           zoom: zoom, stages: 2))
            XCTAssertTrue(result.contains(target))
            XCTAssertEqual(before - sampling.available, 3 * Int(result.width * result.height - side * side))
            return result
        }
        XCTAssertEqual(try grid(1.49), try grid(1.48))
        let sampling = SceneLayerSampling()
        let before = sampling.available
        let box = CGRect(x: 0, y: 0, width: 4050, height: 4050)
        XCTAssertNil(sampling.zoomDetail(source, target: box, scale: 0.81, zoom: 1.001, stages: 8))
        XCTAssertEqual(sampling.available, before)
    }

    /// Alternating two-pixel bands distinguish a trilinear sample from either
    /// bilinear filtering at the original resolution or a single mip.
    private func stripes() -> CIImage {
        var bytes = Data()
        for _ in 0..<24 {
            for x in 0..<24 {
                bytes.append(contentsOf: (x / 2).isMultiple(of: 2) ? [255, 0, 0, 255] : [0, 0, 255, 255])
            }
        }
        return CIImage(bitmapData: bytes, bytesPerRow: 24 * 4, size: CGSize(width: 24, height: 24),
                       format: .RGBA8, colorSpace: nil)
    }

    private func pixel(_ image: CIImage, x: Int, y: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &result, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return result
    }

    func testWarpPixelCentersRetainFractionalTranslationAcrossGridBoundaries() throws {
        for translation in [0.25, 0.49, 0.51, 1.75, -3.25] {
            let matrix = CGAffineTransform(translationX: translation, y: 14.3).scaledBy(x: 0.249, y: 0.249)
            let size = CGSize(width: 293, height: 141)
            let anchor = CGPoint(x: 0.5, y: 0.75)
            let grid = try XCTUnwrap(WarpGrid(matrix: matrix, size: size, anchor: anchor))
            let uv = grid.coordinates
            let point = CGPoint(x: grid.bounds.maxX - 0.5, y: 0.5)
            let local = point.applying(grid.placement).applying(matrix.inverted())
            XCTAssertEqual(point.x / grid.bounds.width * CGFloat(uv.x) + CGFloat(uv.z),
                           local.x / size.width + anchor.x, accuracy: 1e-6)
            XCTAssertEqual(point.y / grid.bounds.height * CGFloat(uv.y) + CGFloat(uv.w),
                           local.y / size.height + anchor.y, accuracy: 1e-6)
            XCTAssertEqual(grid.placement.tx, grid.placement.tx.rounded())
            XCTAssertNil(WarpGrid(matrix: matrix.rotated(by: 0.1), size: size, anchor: anchor))
        }
    }

    func testFullScreenWarpRetains4KSourceAt1080pWithoutStealingTheLastMipBudget() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let original = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let sampling = SceneLayerSampling()
        XCTAssertEqual(sampling.warpSource(original, target: screen, quality: .standard), original)
        XCTAssertNotEqual(sampling.warpSource(original, target: screen, quality: .standard), original)
        XCTAssertGreaterThanOrEqual(sampling.available, 1_048_576)
    }

    func testPaintedWaveRetains4KAtQuarterSizeWithinItsTextureBudget() throws {
        let source = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let target = CGRect(x: 0, y: 0, width: 960, height: 540)
        let sampling = SceneLayerSampling()
        let before = sampling.available
        XCTAssertEqual(sampling.warpSource(source, target: target, quality: .standard, paintedWave: true), source)
        XCTAssertEqual(sampling.available, before - 3840 * 2160)
        XCTAssertNotEqual(sampling.warpSource(source, target: target, quality: .standard, paintedWave: true), source)
        XCTAssertGreaterThanOrEqual(sampling.available, 1_048_576)
        let low = try XCTUnwrap(SceneSampling(tier: .low, maximumDimension: 2048, samples: 1))
        let detail = try XCTUnwrap(SceneLayerSampling().warpSource(source, target: target, quality: low, paintedWave: true))
        XCTAssertLessThanOrEqual(detail.width, 2048)
    }

    func testWarpSamplingKeepsSourceAcrossQuarterScaleAndObeysLimits() throws {
        let source = CGRect(x: 0, y: 0, width: 2125, height: 1564)
        for width in [529, 531, 532] {
            let sampling = SceneLayerSampling()
            let target = CGRect(x: 0, y: 0, width: width, height: 389)
            let before = sampling.available
            XCTAssertEqual(sampling.warpSource(source, target: target, quality: .standard), source)
            XCTAssertEqual(before - sampling.available, 2125 * 1564)
        }
        let target = CGRect(x: 0, y: 0, width: 200, height: 148)
        let widths = try [SceneSampling.Tier.low, .medium, .high, .ultra].map { tier in
            let quality = try XCTUnwrap(SceneSampling(tier: tier, maximumDimension: 8192, samples: 1))
            return try XCTUnwrap(SceneLayerSampling().warpSource(source, target: target, quality: quality)).width
        }
        XCTAssertEqual(widths.sorted(), widths)
        XCTAssertEqual(Set(widths).count, 4)
        let sampling = SceneLayerSampling()
        XCTAssertNil(sampling.warpSource(.infinite, target: target, quality: .standard))
        XCTAssertTrue(sampling.reserveSource(CGRect(x: 0, y: 0, width: 4096, height: 3072)))
        XCTAssertNil(sampling.warpSource(source, target: target, quality: .standard))
        XCTAssertEqual(sampling.available, 0)
    }

    func testFractionalLODUsesAdjacentLevelsAndKeepsCropInOutputSpace() {
        let sampling = SceneLayerSampling()
        let before = sampling.available
        let clip = CGRect(x: 7, y: 8, width: 5, height: 5)
        let move = CGAffineTransform(translationX: 6, y: 7).scaledBy(x: 1.0 / 3, y: 1.0 / 3)
        let image = sampling.place(stripes(), by: move, croppedTo: clip)
        XCTAssertEqual(image.extent, clip)
        let amount = log2(3.0) - 1
        let expected = (0.75 * (1 - amount) + 0.5 * amount) * 255
        XCTAssertEqual(Double(pixel(image, x: 7, y: 9)[0]), expected, accuracy: 2)
        XCTAssertEqual(Double(pixel(image, x: 8, y: 9)[2]), expected, accuracy: 2)
        XCTAssertEqual(pixel(image, x: 7, y: 9)[3], 255)
        XCTAssertEqual(before - sampling.available, 12 * 12 + 6 * 6 + 5 * 5)
    }

    func testExactMipAndReflectedPlacementKeepPixelCenters() {
        let sampling = SceneLayerSampling()
        let before = sampling.available
        let transform = CGAffineTransform(translationX: 6, y: 0).scaledBy(x: -0.25, y: 0.25)
        let image = sampling.place(stripes(), by: transform, croppedTo: CGRect(x: 0, y: 0, width: 6, height: 6))
        for channel in [0, 2] {
            XCTAssertEqual(Double(pixel(image, x: 3, y: 2)[channel]), 128, accuracy: 1)
        }
        XCTAssertEqual(before - sampling.available, 12 * 12 + 6 * 6)
    }

    func testFractionalMipPlacementRetainsSubpixelEdgeInMetalTexture() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let source = CIImage(color: .white).cropped(to: CGRect(x: 64, y: 0, width: 73, height: 56))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 137, height: 56)))
        let transform = CGAffineTransform(translationX: 64.75, y: 10).scaledBy(x: 0.25, y: 0.25)
        let clip = source.extent.applying(transform).integral
        let result = SceneLayerSampling().place(source, by: transform, croppedTo: clip,
                                                pageSize: CGSize(width: 160, height: 64))
        XCTAssertEqual(result.extent, CGRect(x: 65, y: 10, width: 34, height: 14))
        let format = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: Int(clip.width),
                                                            height: Int(clip.height), mipmapped: false)
        format.usage = [.shaderRead, .shaderWrite, .renderTarget]
        format.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: format))
        let buffer = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer())
        let gpu = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        gpu.render(result, to: texture, commandBuffer: buffer, bounds: clip, colorSpace: CGColorSpaceCreateDeviceRGB())
        buffer.commit()
        buffer.waitUntilCompleted()
        XCTAssertEqual(buffer.status, .completed)
        var sample = SIMD4<UInt8>.zero
        // The first pixel center, 64.5, falls outside the translated quad.
        texture.getBytes(&sample, bytesPerRow: 4, from: MTLRegionMake2D(0, 7, 1, 1), mipmapLevel: 0)
        XCTAssertEqual(sample.w, 0)
        texture.getBytes(&sample, bytesPerRow: 4, from: MTLRegionMake2D(16, 7, 1, 1), mipmapLevel: 0)
        // The edge falls at x=16.75 relative to the integral clip.
        XCTAssertEqual(Int(sample.x), 64, accuracy: 2)
    }

    func testNoScratchForNativeScaleOrOversizedPyramid() {
        let sampling = SceneLayerSampling()
        let before = sampling.available
        let input = stripes()
        let image = sampling.place(input, by: .identity, croppedTo: input.extent)
        XCTAssertEqual(pixel(image, x: 0, y: 0), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, x: 2, y: 0), [0, 0, 255, 255])
        let large = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 16_384, height: 8_192))
        let clip = CGRect(x: 0, y: 0, width: 16, height: 8)
        let output = sampling.place(large, by: CGAffineTransform(scaleX: 1.0 / 1024, y: 1.0 / 1024),
                                    croppedTo: clip)
        XCTAssertEqual(output.extent, clip)
        XCTAssertEqual(sampling.available, before)
    }

    func testOriginalWarpTexturesAndPyramidsShareOneAllowance() {
        let sampling = SceneLayerSampling()
        let before = sampling.available
        let frame = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        XCTAssertTrue(sampling.reserveSource(frame))
        XCTAssertFalse(sampling.reserveSource(frame))
        XCTAssertFalse(sampling.reserveSource(frame.offsetBy(dx: 0.5, dy: 0)))
        XCTAssertFalse(sampling.reserveSource(.infinite))
        XCTAssertEqual(sampling.available, before - 3840 * 2160)
        XCTAssertTrue(sampling.reservePyramid(for: CGSize(width: 2048, height: 1024)))
        XCTAssertLessThan(sampling.available, before - 3840 * 2160)
    }

    func testShineDetailPreservesTheNativeGridOnlyWithinTheSharedBudget() {
        let sampling = SceneLayerSampling()
        let source = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let target = CGRect(x: 0, y: 0, width: 256, height: 192)
        let before = sampling.available
        XCTAssertTrue(sampling.reserveShineDetail(source, target: target, stages: 2))
        XCTAssertEqual(before - sampling.available, (1024 * 768 - 256 * 192) * 4)
        let remaining = sampling.available
        XCTAssertFalse(sampling.reserveShineDetail(source, target: target, stages: 2))
        XCTAssertFalse(sampling.reserveShineDetail(.infinite, target: target, stages: 1))
        XCTAssertFalse(sampling.reserveShineDetail(source, target: target, stages: Int.max))
        XCTAssertFalse(sampling.reserveShineDetail(source, target: source, stages: 1))
        XCTAssertEqual(sampling.available, remaining)
    }

    func testWarpDetailChargesOnlyExtraWorkAndPreservesTheNativeLimit() throws {
        let sampling = SceneLayerSampling()
        let source = CGRect(x: 0, y: 0, width: 800, height: 401)
        let before = sampling.available
        let fine = try XCTUnwrap(sampling.reserveWarpDetail(source, scale: 0.25, stages: 4))
        XCTAssertEqual(fine.size, CGSize(width: 350, height: 176))
        XCTAssertEqual(before - sampling.available, (350 * 176 - 200 * 101) * 5)
        let native = try XCTUnwrap(sampling.reserveWarpDetail(source, scale: 0.75, stages: 3))
        XCTAssertEqual(native, source)
        let remaining = sampling.available
        XCTAssertNil(sampling.reserveWarpDetail(source, scale: 0.5, stages: 2))
        XCTAssertNil(sampling.reserveWarpDetail(source, scale: 0, stages: 4))
        XCTAssertNotNil(SceneLayerSampling().reserveWarpDetail(source, scale: 0.1, stages: 4))
        XCTAssertNil(sampling.reserveWarpDetail(source, scale: 1, stages: 4))
        XCTAssertNil(sampling.reserveWarpDetail(.infinite, scale: 0.5, stages: 4))
        XCTAssertNil(sampling.reserveWarpDetail(source, scale: .nan, stages: 4))
        XCTAssertEqual(sampling.available, remaining)
    }

    func testCausticWarpReservesDetailForForegroundCutouts() throws {
        let sampling = SceneLayerSampling()
        XCTAssertTrue(sampling.reserveSource(CGRect(x: 0, y: 0, width: 3072, height: 3072)))
        let available = sampling.available
        let large = CGRect(x: 0, y: 0, width: 2048, height: 1792)
        let first = try XCTUnwrap(sampling.reserveWarpDetail(large, scale: 0.25, stages: 5, caustics: true))
        XCTAssertGreaterThan(first.width, large.width * 0.25)
        XCTAssertGreaterThan(sampling.available, available / 5)
        let small = CGRect(x: 0, y: 0, width: 512, height: 256)
        let second = try XCTUnwrap(sampling.reserveWarpDetail(small, scale: 0.25, stages: 2, caustics: true))
        XCTAssertEqual(second.size, CGSize(width: 224, height: 112))
        XCTAssertNil(sampling.reserveWarpDetail(small, scale: 0.25, stages: 1, caustics: true))
    }

    func testWarpDetailFallsBackWithoutConsumingTheRestOfTheFrame() {
        let sampling = SceneLayerSampling()
        let source = CGRect(x: 0, y: 0, width: 2048, height: 1536)
        XCTAssertNotNil(sampling.reserveWarpDetail(source, scale: 0.25, stages: 5))
        let remaining = sampling.available
        XCTAssertNil(sampling.reserveWarpDetail(source, scale: 0.25, stages: 5))
        XCTAssertNil(sampling.reserveWarpDetail(source, scale: 0.5, stages: 3))
        XCTAssertEqual(sampling.available, remaining)
        XCTAssertTrue(sampling.reserveSource(source))
        let exhausted = SceneLayerSampling()
        XCTAssertTrue(exhausted.reserveSource(CGRect(x: 0, y: 0, width: 4096, height: 3072)))
        XCTAssertNil(exhausted.reserveWarpDetail(source, scale: 0.25, stages: 3))
        XCTAssertEqual(exhausted.available, 0)
    }

    func testFittedSurfaceUsesTheCurrentTextureAcrossLayerChanges() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try SurfaceRenderer()
        let source = CGRect(x: 0, y: 0, width: 72, height: 72)
        let target = CGRect(x: 0, y: 0, width: 24, height: 24)
        let red = CIImage(color: .red).cropped(to: source)
        let blue = CIImage(color: .blue).cropped(to: source)
        var controls = [SIMD4<Float>](repeating: .zero, count: 12)
        controls[0].x = Float(SurfaceEffect.Kind.shake.rawValue)
        for input in [red, red, blue, red] {
            let image = try renderer.apply([input, nil, nil, nil], uniforms: controls, target: target)
            XCTAssertEqual(image.extent, target)
            XCTAssertEqual(pixel(image, x: 12, y: 12), input === red ? [255, 0, 0, 255] : [0, 0, 255, 255])
        }
    }

    func testOddDimensionsWithSolidEdgesPreserveCoverage() {
        let sampling = SceneLayerSampling()
        let source = CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 35, height: 17))
        let clip = CGRect(x: 0, y: 0, width: 11, height: 5)
        let image = sampling.place(source, by: CGAffineTransform(scaleX: 11.0 / 35, y: 5.0 / 17), croppedTo: clip)
        for corner in [(0, 0), (10, 0), (10, 4), (0, 4)] {
            XCTAssertEqual(pixel(image, x: corner.0, y: corner.1), [0, 255, 0, 255])
        }
    }

    func testPaddedPageKeepsTopLeftTexelGridWhenLogicalSizeIsOdd() {
        let sampling = SceneLayerSampling()
        let budget = sampling.available
        let base = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 7, height: 7))
        let patch = CIImage(color: .red).cropped(to: CGRect(x: 2, y: 3, width: 2, height: 2))
        let transform = CGAffineTransform(translationX: 0, y: 0.5).scaledBy(x: 0.5, y: 0.5)
        let image = sampling.place(patch.composited(over: base), by: transform,
                                   croppedTo: CGRect(x: 0, y: 0, width: 4, height: 4),
                                   pageSize: CGSize(width: 32, height: 32))
        XCTAssertEqual(pixel(image, x: 1, y: 2), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, x: 1, y: 1), [0, 0, 255, 255])
        XCTAssertEqual(pixel(image, x: 2, y: 2), [0, 0, 255, 255])
        XCTAssertEqual(pixel(image, x: 3, y: 2)[3], 0)
        XCTAssertEqual(budget - sampling.available, 4 * 4)
    }

    func testPerspectiveMeshInterpolatesAlbedoMipsUsingSharedScratch() throws {
        try requireMeshOutput()
        let sampling = SceneLayerSampling()
        let before = sampling.available
        let size = CGSize(width: 8, height: 8)
        let pass = try MeshPass(meshes: [SceneMesh.plane(size: size, anchor: .zero)])
        let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: true,
                            color: stripes(), normals: nil, emissive: nil, lighting: false,
                            roughness: 0, metalness: 0, emission: 0, reflection: 0, castsShadow: false)
        let image = try pass.render([draw], size: size, lights: [], background: stripes(),
                                    ambient: .white, focalLength: 32, sampling: sampling)
        let amount = log2(3.0) - 1
        let expected = (0.75 * (1 - amount) + 0.5 * amount) * 255
        XCTAssertEqual(Double(pixel(image, x: 1, y: 2)[0]), expected, accuracy: 4)
        XCTAssertEqual(Double(pixel(image, x: 2, y: 2)[2]), expected, accuracy: 4)
        XCTAssertEqual(before - sampling.available, 12 * 12 + 6 * 6 + 3 * 3 + 1)
        let remaining = sampling.available
        XCTAssertFalse(sampling.reservePyramid(for: CGSize(width: 8_192, height: 8_192)))
        XCTAssertEqual(sampling.available, remaining)
    }
}
