// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import simd
import XCTest
@testable import SceneDrawing

final class SynthShaderTests: XCTestCase {
    func testUserAliasesAndPassVariants() throws {
        let bindings = try Bindings(["accent": "0.2 0.4 0.8", "profile": "2.5"])
        let decal: Object = ["textures": ["decal", "wear"], "combos": ["dots": 1],
                             "usershadervalues": ["accent": "tint"]]
        let decalTracks = try SynthShaders.controls(id: 41, pass: decal, bindings: bindings)
        XCTAssertEqual(decalTracks[0].at(0), Vector(0.2, 0.4, 0.8, 1))
        XCTAssertEqual(decalTracks[1].at(0).x, 1)
        let grid: Object = ["textures": ["grid"], "usershadervalues": ["profile": "mountainscale"],
                            "constantshadervalues": ["shading": 0.75]]
        let tracks = try SynthShaders.controls(id: 43, pass: grid, bindings: bindings)
        XCTAssertEqual(tracks[3].at(0).x, 2.5)
        XCTAssertEqual(tracks[4].at(0).x, 0.75)
        let cloud = try SynthShaders.controls(id: 42, pass: ["textures": ["_rt_fullframebuffer", "field"]],
                                              bindings: bindings)
        XCTAssertEqual(cloud[2].at(0).y, -0.0011)
        XCTAssertEqual(cloud[3].at(0), Vector(1.1, 1.1, 0.7, 0.7))
    }

    func testControlsRejectUnknownCombinationsAndWrongSamplerCounts() throws {
        let bindings = try Bindings([:])
        for (id, pass): (Int, Object) in [
            (40, ["textures": ["background"]]),
            (41, ["textures": ["a", "b"], "combos": ["dots": 2]]),
            (41, ["textures": ["a", "b"], "combos": ["other": 0]]),
            (42, ["textures": ["a", "b"], "constantshadervalues": ["horizon": "nan 0 0"]]),
            (43, ["textures": ["a"], "constantshadervalues": ["unknown": 1]]),
            (44, ["textures": ["a"], "constantshadervalues": ["colorsuntop": 1, "ColorSunTop": 0]]),
            (45, ["textures": ["a"]])
        ] {
            XCTAssertThrowsError(try SynthShaders.controls(id: id, pass: pass, bindings: bindings))
        }
        XCTAssertEqual(Set(SynthShaders.layouts.values), Set(40...44))
        XCTAssertTrue(SynthShaders.layouts.keys.allSatisfy { $0.count == 64 && $0.allSatisfy(\.isHexDigit) })
    }

    func testDiscStripesMoveAndScreenEffectsFollowEditorCoordinates() throws {
        try requireMeshOutput()
        let size = CGSize(width: 96, height: 96)
        let bounds = CGRect(origin: .zero, size: size)
        let plane = try SceneMesh.plane(size: size, anchor: .zero)
        let renderer = try MeshPass(meshes: [plane], programs: true)
        let context = CIContext()
        let black = CIImage(color: .black).cropped(to: bounds)
        let wear = black.cropped(to: CGRect(x: 0, y: 48, width: 96, height: 48))
            .composited(over: CIImage(color: .clear).cropped(to: bounds))
        func pixels(_ id: Int, _ time: Double, _ values: Object = [:]) throws -> [UInt8] {
            let maps = [40: ["a", "b", "wear", "d"], 42: ["_rt_fullframebuffer", "b"]]
            let settings: Object = ["textures": maps[id] ?? ["a"],
                                    "constantshadervalues": values]
            let controls = try SynthShaders.controls(id: id, pass: settings, bindings: Bindings([:]))
            let program = MeshProgram(id: id, controls: controls, testsDepth: false, writesDepth: false,
                                      cullsBack: false, reflection: false)
            let draw = MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: false,
                                color: black, normals: black, emissive: id == 40 ? wear : nil,
                                lighting: false, roughness: 0, metalness: 0, emission: 0,
                                reflection: 0, castsShadow: false, program: program)
            let result = try renderer.render([draw], size: size, lights: [], background: black, ambient: .zero,
                                             focalLength: 64, time: time)
            var bytes = [UInt8](repeating: 0, count: 96 * 96 * 4)
            context.render(result, toBitmap: &bytes, rowBytes: 96 * 4, bounds: bounds,
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return bytes
        }
        // Core Image writes the bitmap starting with the top scanline.
        let start = try pixels(44, 0)
        XCTAssertEqual(start[0], 0)
        XCTAssertGreaterThan(start[(23 * 96 + 48) * 4 + 1], 150)
        XCTAssertFalse(try pixels(44, .pi) == start)
        XCTAssertTrue(try pixels(44, 432_000) == start)
        let sky = try pixels(42, 0, ["clouds": "0 0 0", "horizon": "0 0 0.5"])
        XCTAssertGreaterThan(sky[(57 * 96 + 48) * 4 + 2], 245)
        XCTAssertLessThan(sky[(3 * 96 + 48) * 4 + 2], 5)
        // Projected wear should darken only the top of this centered pair.
        let field = try pixels(40, 0, ["tint": "0.35 0.35 0.35"])
        XCTAssertLessThan(field[(32 * 96 + 48) * 4], 5)
        XCTAssertGreaterThan(field[(63 * 96 + 48) * 4], 50)
    }

    func testSampledTintUsesGreenLightMaskAndSignedQuadraticSpeed() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        let renderer = try SurfaceRenderer()
        let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
        let mask = CIImage(color: .green).cropped(to: rect)
        let ramp = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 8))
            .composited(over: CIImage(color: .blue).cropped(to: rect))
        let context = CIContext()
        func sample(_ speed: Float, _ mode: Float) throws -> [UInt8] {
            var uniforms = [SIMD4<Float>](repeating: .zero, count: 12)
            uniforms[0] = SIMD4(Float(SurfaceEffect.Kind.sampledTint.rawValue), 1, 1, 2)
            let settings: [Float] = [speed, 1, 1, mode, 1]
            for (i, value) in settings.enumerated() { uniforms[i + 1].x = value }
            let result = try renderer.apply([mask, nil, ramp, nil], uniforms: uniforms)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(result, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return pixel
        }
        // At one second the signed shift is a quarter of the ramp. The
        // radial mode subtracts it, while the other two modes add it.
        XCTAssertEqual(try sample(0.5, 0), [0, 0, 255, 255])
        XCTAssertEqual(try sample(-0.5, 0), [255, 0, 0, 255])
        XCTAssertEqual(try sample(0.5, 1), [0, 0, 255, 255])
        XCTAssertEqual(try sample(0.5, 2), [255, 0, 0, 255])
    }

    func testSampledGrainUsesAuxiliaryTextureAndCanBeDisabled() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        let renderer = try SurfaceRenderer()
        let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
        let input = CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)).cropped(to: rect)
        let context = CIContext()
        func level(_ signal: CIColor, _ enabled: Float) throws -> UInt8 {
            var uniforms = [SIMD4<Float>](repeating: .zero, count: 12)
            uniforms[0] = SIMD4(Float(SurfaceEffect.Kind.sampledGrain.rawValue), 0.25, 1, 2)
            let settings: [Float] = [1, 0.5, 4.8, 0.5, enabled, 12, 1]
            for (i, value) in settings.enumerated() { uniforms[i + 1].x = value }
            let map = CIImage(color: signal).cropped(to: rect)
            let result = try renderer.apply([input, nil, map, nil], uniforms: uniforms)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(result, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return pixel[0]
        }
        let disabled = try level(.white, 0)
        XCTAssertEqual(try level(.black, 0), disabled)
        XCTAssertLessThan(try level(.black, 1), disabled)
        XCTAssertGreaterThan(try level(.white, 1), disabled)
    }
}

extension SynthShaderTests {
    func testTerrainMovesInWorldSpaceAndRepeatsOnClockRollover() throws {
        try requireMeshOutput()
        let size = CGSize(width: 80, height: 80)
        let bounds = CGRect(origin: .zero, size: size)
        let background = CIImage(color: .black).cropped(to: bounds)
        func vertex(_ x: Float, _ y: Float) -> MeshVertex {
            MeshVertex(SIMD3(x - 0.5, 0, y - 0.5), SIMD3(0, 1, 0), SIMD2(x, y))
        }
        let tile = try SceneMesh(vertices: [vertex(0, 0), vertex(1, 0), vertex(1, 1),
                                            vertex(0, 0), vertex(1, 1), vertex(0, 1)])
        let renderer = try MeshPass(meshes: [tile], programs: true)
        let camera = SceneWorldCamera.View(clip: matrix_identity_float4x4, eye: SIMD3(0, 0, 2))
        var model = simd_float4x4(simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0)))
        model.columns.3.z = 0.5
        let tracks = try SynthShaders.controls(id: 43, pass: ["textures": ["plane"]], bindings: Bindings([:]))
        let program = MeshProgram(id: 43, controls: tracks, testsDepth: true, writesDepth: true,
                                  cullsBack: false, reflection: false)
        let draw = MeshDraw(index: 0, transform: model, perspective: true, color: background,
                            normals: nil, emissive: nil, lighting: false, roughness: 0,
                            metalness: 0, emission: 0, reflection: 0, castsShadow: false, program: program)
        let context = CIContext()
        func pixels(_ time: Double) throws -> [UInt8] {
            let output = try renderer.render([draw], size: size, lights: [], background: background,
                                             ambient: .zero, focalLength: 1, camera: camera, time: time)
            var bytes = [UInt8](repeating: 0, count: 80 * 80 * 4)
            context.render(output, toBitmap: &bytes, rowBytes: 80 * 4, bounds: bounds,
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return bytes
        }
        let start = try pixels(0)
        XCTAssertTrue(stride(from: 0, to: start.count, by: 4).contains { start[$0] > 20 })
        XCTAssertFalse(try pixels(0.25) == start)
        XCTAssertTrue(try pixels(432_000) == start)
    }

    func testMaterialNameAloneDoesNotEnableSampledEffects() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = [
            "scene.json": "{}",
            "effects/filmgrain/effect.json": #"{"passes":[{"material":"materials/grain.json"}]}"#,
            "materials/grain.json": #"{"passes":[{"shader":"effects/filmgrain"}]}"#,
            "shaders/effects/filmgrain.vert": "void main(){}",
            "shaders/effects/filmgrain.frag": "void main(){gl_FragColor=vec4(1);}"
        ]
        for (name, text) in fixture {
            let file = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let resources = SceneResources(try SceneArchive(manifestURL: folder.appendingPathComponent("scene.json")))
        for layout in [SampledEffectLayout.grain, .tint] {
            let pass = try layout.resolve(path: "effects/filmgrain/effect.json", overrides: [],
                                          resources: resources, bindings: Bindings([:]))
            XCTAssertNil(pass)
        }
    }
}
