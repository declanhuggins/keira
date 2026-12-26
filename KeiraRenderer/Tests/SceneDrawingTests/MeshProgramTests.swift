// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import simd
import XCTest
@testable import SceneDrawing

final class MeshProgramTests: XCTestCase {
    func testMaterialDepthSpellingsAndTransparentPass() throws {
        func state(_ pass: Object) throws -> MeshProgram {
            try MeshProgram.renderState(id: 1, controls: [], pass: pass, reflection: false)
        }
        let opaque = try state([:])
        XCTAssertTrue(opaque.testsDepth && opaque.writesDepth && opaque.cullsBack)
        XCTAssertFalse(opaque.translucent)
        for pair in [("depthtest", "depthwrite"), ("depthtesting", "depthwriting")] {
            let glass = try state([pair.0: "disabled", pair.1: "disabled", "cullmode": "nocull", "blending": "translucent"])
            XCTAssertFalse(glass.testsDepth || glass.writesDepth || glass.cullsBack)
            XCTAssertTrue(glass.translucent)
            XCTAssertThrowsError(try state([pair.1: "sometimes"]))
        }
        XCTAssertTrue(try state(["depthwrite": "enabled", "depthwriting": "disabled"]).writesDepth)
    }

    func testRepeatSamplerBlendsAcrossModelTextureSeam() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let plane = try SceneMesh.plane(size: CGSize(width: 2, height: 2), anchor: CGPoint(x: 0.5, y: 0.5))
        let renderer = try MeshPass(meshes: [plane])
        let context = CIContext(mtlDevice: device)
        let size = CGSize(width: 16, height: 16)
        let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let blue = CIImage(color: .blue).cropped(to: CGRect(x: 1, y: 0, width: 1, height: 1))
        let eye = SceneWorldCamera.View(clip: matrix_identity_float4x4, eye: SIMD3(0, 0, 2))
        func leftEdge(tiled: Bool) throws -> [UInt8] {
            var transform = matrix_identity_float4x4
            transform.columns.3.z = 0.5
            let draw = MeshDraw(index: 0, transform: transform, perspective: true,
                                color: red.composited(over: blue), normals: nil, emissive: nil,
                                lighting: false, roughness: 0, metalness: 0, emission: 0,
                                reflection: 0, castsShadow: false, tileColor: tiled)
            let result = try renderer.render([draw], size: size, lights: [], background: black,
                                             ambient: .white, focalLength: 8, camera: eye)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(result, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 8, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return pixel
        }
        let clamped = try leftEdge(tiled: false)
        XCTAssertGreaterThan(clamped[0], 240)
        XCTAssertLessThan(clamped[2], 5)
        let repeated = try leftEdge(tiled: true)
        XCTAssertGreaterThan(repeated[2], 80)
        XCTAssertGreaterThan(repeated[0], repeated[2])
    }

    func testPackedModelNormalsAndBakedOcclusion() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let plane = try SceneMesh.plane(size: CGSize(width: 2, height: 2), anchor: CGPoint(x: 0.5, y: 0.5))
        let renderer = try MeshPass(meshes: [plane])
        let context = CIContext(mtlDevice: device)
        let size = CGSize(width: 16, height: 16)
        let frame = CGRect(origin: .zero, size: size)
        let white = CIImage(color: .white).cropped(to: frame)
        let black = CIImage(color: .black).cropped(to: frame)
        let eye = SceneWorldCamera.View(clip: matrix_identity_float4x4, eye: SIMD3(0, 0, 2))
        let light = MeshLight(positionAndKind: .zero, colorAndRange: SIMD4(0.6, 0.6, 0.6, 1),
                              directionAndCone: SIMD4(0, 0, 1, 0), effects: .zero)
        func sample(_ format: Int, alpha: CGFloat = 0.5, blocked: Bool = false) throws -> Int {
            let data = CIColor(red: format == 8 ? 0.5 : 1, green: 0.5, blue: 0, alpha: alpha,
                               colorSpace: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
            let packed = CIImage(color: try XCTUnwrap(data)).cropped(to: frame)
            var model = matrix_identity_float4x4
            model.columns.3.z = 0.5
            let draw = MeshDraw(index: 0, transform: model, perspective: true,
                                color: white, normals: packed, emissive: nil, lighting: true,
                                roughness: 1, metalness: 0, emission: 0, reflection: 0,
                                castsShadow: false, lightMap: blocked ? black : white, normalFormat: format)
            let result = try renderer.render([draw], size: size, lights: [light], background: black,
                                             ambient: .zero, focalLength: 8, camera: eye)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(result, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return Int(pixel[0])
        }
        for format in [4, 6, 7, 8] {
            XCTAssertGreaterThan(try sample(format), 190)
            XCTAssertLessThan(try sample(format, alpha: 1), 10)
            XCTAssertLessThan(try sample(format, blocked: true), 5)
        }
    }

    func testMirrorOnlyUsesExplicitlyReflectedSurfacesAndNeverFeedsItself() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let size = CGSize(width: 32, height: 32)
        let plane = try SceneMesh.plane(size: CGSize(width: 2, height: 2), anchor: CGPoint(x: 0.5, y: 0.5))
        let renderer = try MeshPass(meshes: [plane, plane], programs: true)
        let context = CIContext(mtlDevice: device)
        let crop = CGRect(origin: .zero, size: size)
        let black = CIImage(color: .black).cropped(to: crop)
        let neutral = CIImage(color: CIColor(red: 0, green: 0.5, blue: 0.5)).cropped(to: crop)
        let backing = try MeshProgram.renderState(id: 2, controls: [Track(Vector(1, 0, 0, 1))],
                                                 pass: ["cullmode": "nocull"], reflection: false)
        let grid = try MeshProgram.renderState(id: 3, controls: [], pass: ["cullmode": "nocull"], reflection: true)
        let eye = SceneWorldCamera.View(clip: matrix_identity_float4x4, eye: SIMD3(0, 0, 2))
        func sample(_ enabled: Bool) throws -> [UInt8] {
            var model = matrix_identity_float4x4
            model.columns.3.z = 0.5
            let sky = MeshDraw(index: 0, transform: model, perspective: true, color: black, normals: nil,
                               emissive: nil, lighting: false, roughness: 0, metalness: 0, emission: 0,
                               reflection: 0, castsShadow: false, program: backing, reflected: enabled)
            let floor = MeshDraw(index: 1, transform: matrix_identity_float4x4, perspective: true,
                                 color: neutral, normals: black, emissive: nil, lighting: false, roughness: 0,
                                 metalness: 0, emission: 0, reflection: 0, castsShadow: false, program: grid)
            let result = try renderer.render([sky, floor], size: size, lights: [], background: black,
                                             ambient: .white, focalLength: 16, camera: eye)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(result, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 16, y: 16, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return pixel
        }
        let off = try sample(false)
        let on = try sample(true)
        XCTAssertGreaterThan(Int(on[0]) - Int(off[0]), 80)
        XCTAssertLessThan(on[1], 5)
        XCTAssertEqual(try sample(false), off)
    }
}
