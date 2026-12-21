// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import simd
import XCTest
@testable import SceneDrawing

final class VehicleShaderTests: XCTestCase {
    func testPaintBindingsSpecularTimelineAndMapEncoding() throws {
        let ramp: Object = ["mode": "single", "fps": 1,
                            "keyframes": [["frame": 0, "value": 0], ["frame": 1, "value": 0.8]]]
        let settings: Object = ["paintcolor": "0 0 1", "specularstrength": ["animation": ramp, "value": 0]]
        let pass: Object = [
            "textures": ["exterior", "normal"],
            "combos": ["METAL": 1, "paintwork": 1, "normalmap": 1, "TEX1FORMAT": 4],
            "usershadervalues": ["body": "PaintColor", "trim": "paintcolorstripes", "sky": "ambientcolor"],
            "constantshadervalues": settings
        ]
        let linked = try Bindings(["body": "1 0 0", "trim": "0.4 0.6 0.7"])
        let controls = try VehicleShaders.controls(id: 1, pass: pass, bindings: linked)
        XCTAssertEqual(controls.count, 8)
        XCTAssertEqual(controls[0].at(0), Vector(1, 0, 0, 1))
        XCTAssertEqual(controls[1].at(0), Vector(0.4, 0.6, 0.7, 0))
        XCTAssertEqual(controls[2].at(0), .white)
        XCTAssertFalse(controls[3].isConstant)
        XCTAssertEqual(controls[3].at(1).x, 0.8, accuracy: 0.0001)
        XCTAssertEqual(controls[6].at(0), Vector(1, 1, 1, 0))
        XCTAssertEqual(controls[7].at(0), Vector(0, 4, 1, 0))
        let fallback = try VehicleShaders.controls(id: 1, pass: pass, bindings: Bindings([:]))
        XCTAssertEqual(fallback[0].at(0), Vector(0, 0, 1, 1))
    }

    func testTranslucencyReflectionAndUntexturedLayouts() throws {
        let bindings = try Bindings(["sky": "0.3 0.1 0.2"])
        let glass: Object = ["textures": ["glass"], "blending": "translucent"]
        let pane = try VehicleShaders.controls(id: 1, pass: glass, bindings: bindings)
        XCTAssertEqual(pane[7].at(0).z, 0.4)
        let tint = try VehicleShaders.controls(id: 2, pass: ["usershadervalues": ["sky": "tint"]], bindings: bindings)
        XCTAssertEqual(tint[0].at(0), Vector(0.3, 0.1, 0.2, 1))
        let floor: Object = ["textures": ["surface", "_rt_Reflection"]]
        XCTAssertTrue(try VehicleShaders.controls(id: 3, pass: floor, bindings: bindings).isEmpty)
        XCTAssertTrue(try VehicleShaders.controls(id: 4, pass: [:], bindings: bindings).isEmpty)
        let lamp: Object = ["textures": ["light"], "combos": ["selfillum": 1]]
        XCTAssertEqual(try VehicleShaders.controls(id: 5, pass: lamp, bindings: bindings)[0].at(0).x, 1)
        for id in 6...9 {
            XCTAssertTrue(try VehicleShaders.controls(id: id, pass: ["textures": ["art"]], bindings: bindings).isEmpty)
        }
    }

    func testOverlappingExhaustTestsOpaqueDepthAndRespectsWriteOverrides() throws {
        func state(_ pass: Object) throws -> MeshProgram {
            try MeshProgram.renderState(id: 6, controls: [], pass: pass, reflection: false)
        }
        for name in ["additive", "Add"] {
            let plume = try state(["blending": name])
            XCTAssertTrue(plume.testsDepth)
            XCTAssertFalse(plume.writesDepth)
            for key in ["depthwrite", "depthwriting"] {
                XCTAssertTrue(try state(["blending": name, key: "enabled"]).writesDepth)
                XCTAssertFalse(try state(["blending": name, key: "disabled"]).writesDepth)
                XCTAssertThrowsError(try state(["blending": name, key: "sometimes"]))
            }
        }
        XCTAssertTrue(try state(["blending": "normal"]).writesDepth)
    }

    func testMalformedControlsAndWrongSamplerOrdersAreRejected() throws {
        let bindings = try Bindings([:])
        let invalid: [(Int, Object)] = [
            (1, ["textures": ["color"], "combos": ["normalmap": 1]]),
            (1, ["textures": ["color"], "combos": ["metal": 2]]),
            (1, ["textures": ["color"], "combos": ["TEX1FORMAT": 99]]),
            (1, ["textures": ["color"], "constantshadervalues": ["PaintColor": "1 0 1", "paintcolor": "0 0 0"]]),
            (1, ["textures": ["color"], "constantshadervalues": ["specularpower": Double.infinity]]),
            (2, ["textures": ["not-a-dome"]]),
            (3, ["textures": ["_rt_Reflection", "surface"]]),
            (3, ["textures": ["surface", "_rt_FullFrameBuffer"]]),
            (4, ["combos": ["unsupported": 1]]),
            (4, ["vertexshader": "custom"]),
            (5, ["textures": ["art"], "combos": ["selfillum": 1.5]]),
            (6, ["textures": [NSNull()]]),
            (7, ["textures": ["_rt_Reflection"]]),
            (8, ["textures": [""]]),
            (9, ["textures": ["art"], "constantshadervalues": ["unknown": 1]]),
            (10, [:])
        ]
        for (id, pass) in invalid {
            XCTAssertThrowsError(try VehicleShaders.controls(id: id, pass: pass, bindings: bindings), "Layout \(id)")
        }
    }

    func testPackedPaintMaskSelectsBodyOrStripeOnMetal() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        let quad = try SceneMesh.plane(size: rect.size, anchor: .zero)
        let renderer = try MeshPass(meshes: [quad], programs: true)
        let context = CIContext(mtlDevice: device)
        let pass: Object = [
            "textures": ["paint", "normal"],
            "combos": ["normalmap": 1, "paintwork": 1],
            "constantshadervalues": ["specularstrength": 0, "paintcolor": "1 0 0", "paintcolorstripes": "0 0 1"]
        ]
        let values = try VehicleShaders.controls(id: 1, pass: pass, bindings: Bindings([:]))
        let program = MeshProgram(id: 1, controls: values, testsDepth: true, writesDepth: true,
                                  cullsBack: false, reflection: false)
        let stripe = CIImage(color: .yellow).cropped(to: CGRect(x: 8, y: 0, width: 8, height: 16))
        let mask = stripe.composited(over: CIImage(color: .green).cropped(to: rect))
        let normal = CIImage(color: CIColor(red: 1, green: 0.5, blue: 0, alpha: 0.5)).cropped(to: rect)
        let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: false, color: mask,
                            normals: normal, emissive: nil, lighting: false, roughness: 0, metalness: 0,
                            emission: 0, reflection: 0, castsShadow: false, program: program)
        let image = try renderer.render([draw], size: rect.size, lights: [], background: mask,
                                        ambient: .white, focalLength: 32)
        func pixel(_ x: CGFloat) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: 8, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return bytes
        }
        let left = pixel(4), right = pixel(12)
        XCTAssertGreaterThan(left[0], 50)
        XCTAssertLessThan(left[2], 5)
        XCTAssertLessThan(right[0], 5)
        XCTAssertGreaterThan(right[2], 50)
        XCTAssertEqual(left[3], 255)
        XCTAssertEqual(right[3], 255)
    }

    func testExhaustStripsAnimateIndependentlyAndSeekExactly() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let size = CGSize(width: 32, height: 32)
        let quad = try SceneMesh.plane(size: CGSize(width: 2, height: 2), anchor: CGPoint(x: 0.5, y: 0.5))
        let renderer = try MeshPass(meshes: [quad], programs: true)
        let context = CIContext(mtlDevice: device)
        let program = MeshProgram(id: 6, controls: [], testsDepth: false, writesDepth: false,
                                  cullsBack: false, reflection: false)
        let art = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
        let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: false,
                            color: art, normals: nil, emissive: nil, lighting: false, roughness: 0,
                            metalness: 0, emission: 0, reflection: 0, castsShadow: false, program: program)
        func samples(_ time: Double) throws -> [Int] {
            let image = try renderer.render([draw], size: size, lights: [], background: art,
                                            ambient: .white, focalLength: 32, time: time)
            return [8, 24].map { x in
                var bytes = [UInt8](repeating: 0, count: 4)
                context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: 20, width: 1, height: 1),
                               format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                return Int(bytes[0])
            }
        }
        let first = try samples(.pi / 10)
        let second = try samples(3 * .pi / 10)
        XCTAssertGreaterThan(first[0] - second[0], 15)
        XCTAssertGreaterThan(second[1] - first[1], 15)
        XCTAssertEqual(try samples(.pi / 10), first)
    }

    func testSurfaceNormalsShadowInterpolationAndGlassCoverageOnMetal() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        let quad = try SceneMesh.plane(size: rect.size, anchor: .zero)
        let renderer = try MeshPass(meshes: [quad], programs: true)
        let context = CIContext(mtlDevice: device)
        let white = CIImage(color: .white).cropped(to: rect)
        func pixel(_ id: Int, _ pass: Object, green: CGFloat? = nil, x: CGFloat = 8) throws -> [UInt8] {
            let controls = try VehicleShaders.controls(id: id, pass: pass, bindings: Bindings([:]))
            let program = MeshProgram(id: id, controls: controls, testsDepth: true, writesDepth: true,
                                      cullsBack: false, reflection: false)
            let normal = green.map {
                CIImage(color: CIColor(red: 1, green: $0, blue: 0, alpha: 0.5)).cropped(to: rect)
            }
            let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: false, color: white,
                                normals: normal, emissive: nil, lighting: false, roughness: 0, metalness: 0,
                                emission: 0, reflection: 0, castsShadow: false, program: program)
            let image = try renderer.render([draw], size: rect.size, lights: [], background: white,
                                            ambient: .white, focalLength: 32, displayBlending: true)
            var sample = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &sample, rowBytes: 4, bounds: CGRect(x: x, y: 8, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return sample
        }
        let paint: Object = ["textures": ["white", "normal"], "combos": ["normalmap": 1],
                             "constantshadervalues": ["specularstrength": 0]]
        let up = try pixel(1, paint, green: 1), down = try pixel(1, paint, green: 0)
        XCTAssertGreaterThan(Int(up[0]) - Int(down[0]), 50)
        // A two-row shadow mesh has 0 and 80% coverage at its edges.
        let shadow = try pixel(4, [:])
        XCTAssertEqual(Int(shadow[3]), 102, accuracy: 8)
        let glass = try pixel(1, ["textures": ["white"], "blending": "translucent",
                                  "constantshadervalues": ["specularstrength": 5, "specularpower": 0]])
        XCTAssertEqual(Int(glass[3]), 102, accuracy: 1)
        XCTAssertEqual(Int(glass[0]), Int(glass[3]), accuracy: 1)
        // A bright reflection in the second sampler can reach 2x intensity.
        // At x = 1.5 the grid is halfway through its radial fade.
        let grid = try pixel(3, ["textures": ["surface", "_rt_Reflection"]], green: 1, x: 1)
        XCTAssertEqual(Int(grid[3]), 128, accuracy: 1)
        XCTAssertEqual(Int(grid[0]), Int(grid[3]), accuracy: 1)
    }
}
