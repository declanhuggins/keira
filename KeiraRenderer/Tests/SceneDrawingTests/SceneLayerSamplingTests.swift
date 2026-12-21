// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import simd
import XCTest
@testable import SceneDrawing

final class SceneLayerSamplingTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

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
        XCTAssertNil(sampling.reserveWarpDetail(source, scale: 0.1, stages: 4))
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
