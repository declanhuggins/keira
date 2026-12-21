// SPDX-License-Identifier: MIT

import CoreImage
import simd
import XCTest
@testable import SceneDrawing

final class MolecularShaderTests: XCTestCase {
    func testSurfaceControlsResolveAliasesAndKeepUnmappedDefaults() throws {
        let pass: Object = [
            "textures": ["clouds", "pattern"],
            "combos": ["GRADIENT_FADE": 1],
            "usershadervalues": ["accent": "Tint", "sky": "Tint2"]
        ]
        let values = try MolecularShaders.controls(id: 22, pass: pass, bindings: Bindings(["accent": "0.3 0.1 0.7"]))
        XCTAssertEqual(values.count, 3)
        XCTAssertEqual(values[0].at(0), Vector(0.3, 0.1, 0.7, 1))
        XCTAssertEqual(values[1].at(0), Vector(0.5, 0.5, 0.5, 1))
        XCTAssertEqual(values[2].at(0).x, 1)

        let ribbon: Object = [
            "textures": ["band"],
            "constantshadervalues": ["Freq": 2, "Scroll speed": -0.5, "tint": "0.25 1 0.5"]
        ]
        let scroll = try MolecularShaders.controls(id: 23, pass: ribbon, bindings: Bindings([:]))
        XCTAssertEqual(scroll.map { $0.at(1).x }, [0.25, 2, -0.5])
    }

    func testMalformedOrUnsupportedSurfaceInputsFailClosed() throws {
        let bindings = try Bindings([:])
        let invalid: [(Int, Object)] = [
            (19, ["textures": ["one"]]),
            (20, ["textures": ["one", "two"]]),
            (21, ["textures": ["_rt_fullframebuffer"]]),
            (21, ["textures": ["one"], "constantshadervalues": ["Metal": 1, "metal": 0]]),
            (22, ["textures": ["one", "two"], "combos": ["GRADIENT_FADE": 2]]),
            (22, ["textures": ["one", "two"], "combos": ["UNKNOWN": 0]]),
            (23, ["textures": ["one"], "constantshadervalues": ["Freq": Double.infinity]]),
            (24, ["textures": ["one"], "constantshadervalues": ["unrecognized": 1]])
        ]
        for (id, pass) in invalid {
            XCTAssertThrowsError(try MolecularShaders.controls(id: id, pass: pass, bindings: bindings))
        }
    }

    func testRadialAudioDisplacementAndScrewMotionOnMetal() throws {
        try requireMeshOutput()
        let size = CGSize(width: 64, height: 64)
        let bounds = CGRect(origin: .zero, size: size)
        let quad = try SceneMesh.plane(size: CGSize(width: 0.5, height: 0.5), anchor: CGPoint(x: 0.5, y: 0.5))
        let renderer = try MeshPass(meshes: [quad], programs: true)
        let context = CIContext()
        let camera = SceneWorldCamera.View(clip: matrix_identity_float4x4, eye: SIMD3(0, 0, 2))
        var transform = matrix_identity_float4x4
        transform.columns.3.z = 0.5
        func frame(_ id: Int, _ time: Double, active: Range<Int> = 0..<0) throws -> [UInt8] {
            let controls = try MolecularShaders.controls(id: id, pass: ["textures": ["color"]], bindings: Bindings([:]))
            let program = MeshProgram(id: id, controls: controls, testsDepth: true, writesDepth: true,
                                      cullsBack: false, reflection: false)
            let draw = MeshDraw(index: 0, transform: transform, perspective: true,
                                color: CIImage(color: .white).cropped(to: bounds), normals: nil, emissive: nil,
                                lighting: false, roughness: 0, metalness: 0, emission: 0, reflection: 0,
                                castsShadow: false, program: program)
            let image = try renderer.render([draw], size: size, lights: [],
                                            background: CIImage(color: .black).cropped(to: bounds),
                                            ambient: .white, focalLength: 8, camera: camera, time: time,
                                            spectrum: (0..<128).map { active.contains($0) ? 1 : 0 }, sky: .white)
            var rgba = [UInt8](repeating: 0, count: 64 * 64 * 4)
            context.render(image, toBitmap: &rgba, rowBytes: 64 * 4, bounds: bounds, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return stride(from: 0, to: rgba.count, by: 4).map { rgba[$0] }
        }
        let resting = try frame(21, 0).filter { $0 > 0 }.count
        XCTAssertGreaterThan(resting, 0)
        XCTAssertGreaterThan(try frame(21, .pi / 2).filter { $0 > 0 }.count, resting)
        XCTAssertGreaterThan(try frame(21, 0, active: 32..<64).filter { $0 > 0 }.count, resting)
        XCTAssertEqual(try frame(21, 0, active: 64..<128).filter { $0 > 0 }.count, resting)
        let start = try frame(24, 0)
        XCTAssertTrue(start.contains { $0 > 0 })
        XCTAssertFalse(try frame(24, 2.5) == start)
        XCTAssertTrue(try frame(24, 10) == start)
    }

    func testFinPhaseUsesAuthoredVAndLampGlintIsIndependentOfTint() throws {
        try requireMeshOutput()
        let size = CGSize(width: 65, height: 65)
        let bounds = CGRect(origin: .zero, size: size)
        let quad = try SceneMesh.plane(size: CGSize(width: 1, height: 1), anchor: CGPoint(x: 0.5, y: 0.5))
        // The mesh loader stores bottom-up V. A stored 1/8 therefore
        // corresponds to a displacement phase of 7/8 in the model.
        let panel = try SceneMesh(vertices: quad.vertices.map { MeshVertex($0.point, SIMD3(0, 0, 1), SIMD2(0, 0.125)) })
        let renderer = try MeshPass(meshes: [panel], programs: true)
        let controls = try MolecularShaders.controls(id: 21, pass: [
            "textures": ["surface"], "constantshadervalues": ["tint": "1 0 0"]
        ], bindings: Bindings([:]))
        let program = MeshProgram(id: 21, controls: controls, testsDepth: true, writesDepth: true,
                                  cullsBack: false, reflection: false)
        var model = matrix_identity_float4x4
        model.columns.3.z = 0.5
        let draw = MeshDraw(index: 0, transform: model, perspective: true,
                            color: CIImage(color: .white).cropped(to: bounds), normals: nil, emissive: nil,
                            lighting: false, roughness: 0, metalness: 0, emission: 0, reflection: 0,
                            castsShadow: false, program: program)
        let camera = SceneWorldCamera.View(clip: matrix_identity_float4x4, eye: SIMD3(0, 0, 2.5))
        let lamp = MeshLight(positionAndKind: SIMD4(0, 0, 2.5, 1), colorAndRange: SIMD4(1, 1, 1, 4),
                             directionAndCone: .zero, effects: .zero)
        let context = CIContext()
        func frame(_ time: Double) throws -> [UInt8] {
            let image = try renderer.render([draw], size: size, lights: [lamp],
                                            background: CIImage(color: .black).cropped(to: bounds),
                                            ambient: .zero, focalLength: 8, camera: camera, time: time)
            var rgba = [UInt8](repeating: 0, count: 65 * 65 * 4)
            context.render(image, toBitmap: &rgba, rowBytes: 65 * 4, bounds: bounds, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return rgba
        }
        let resting = try frame(0), extended = try frame(.pi)
        let center = (32 * 65 + 32) * 4
        XCTAssertEqual(resting[center], 128, accuracy: 1)
        XCTAssertEqual(resting[center + 1], 64, accuracy: 1)
        XCTAssertEqual(resting[center + 2], 64, accuracy: 1)
        XCTAssertEqual(resting[center + 20 * 4], 0)
        XCTAssertGreaterThan(extended[center + 20 * 4], 0)
    }

    func testAnimatedBackdropGradientMaskAndWrappingRibbonOnMetal() throws {
        try requireMeshOutput()
        let size = CGSize(width: 64, height: 64)
        let bounds = CGRect(origin: .zero, size: size)
        let quad = try SceneMesh.plane(size: CGSize(width: 2, height: 2), anchor: CGPoint(x: 0.5, y: 0.5))
        let renderer = try MeshPass(meshes: [quad], programs: true)
        let camera = SceneWorldCamera.View(clip: matrix_identity_float4x4, eye: SIMD3(0, 0, 2))
        let context = CIContext()
        let clear = CIImage(color: .clear).cropped(to: bounds)
        let band = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))
            .composited(over: clear)
        func sample(_ id: Int, _ time: Double, controls: Object) throws -> [UInt8] {
            let tracks = try MolecularShaders.controls(id: id, pass: controls, bindings: Bindings([:]))
            let program = MeshProgram(id: id, controls: tracks, testsDepth: false, writesDepth: false,
                                      cullsBack: false, reflection: false)
            let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: true,
                                color: band, normals: band, emissive: clear, lighting: false,
                                roughness: 0, metalness: 0, emission: 0, reflection: 0,
                                castsShadow: false, program: program)
            let image = try renderer.render([draw], size: size, lights: [], background: clear,
                                            ambient: .white, focalLength: 8, camera: camera, time: time)
            var rgba = [UInt8](repeating: 0, count: 64 * 64 * 4)
            context.render(image, toBitmap: &rgba, rowBytes: 64 * 4, bounds: bounds, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return rgba
        }

        let clouds: Object = ["textures": ["lattice", "cloud", "mask"]]
        let first = try sample(20, 0, controls: clouds)
        XCTAssertFalse(try sample(20, 12, controls: clouds) == first)

        let gradient = try sample(22, 0, controls: ["textures": ["cloud", "pattern"],
                                                  "combos": ["GRADIENT_FADE": 1]])
        XCTAssertEqual(gradient[3], 255)
        XCTAssertEqual(gradient[32 * 64 * 4 + 3], 0)
        // The upper half receives the cloud band. The lower half still
        // receives a faint, minified lattice from the second sampler.
        XCTAssertGreaterThan(gradient[8 * 64 * 4], 100)
        XCTAssertLessThan(gradient[56 * 64 * 4], 25)

        let ribbon: Object = ["textures": ["band"], "constantshadervalues": ["Freq": 1, "Scroll speed": -0.25]]
        let initial = try sample(23, 0, controls: ribbon)
        let advanced = try sample(23, 10, controls: ribbon)
        XCTAssertGreaterThan(advanced[8 * 64 * 4], 0)
        XCTAssertEqual(advanced[24 * 64 * 4], 0)
        XCTAssertTrue(try sample(23, 40, controls: ribbon) == initial)
    }
}
