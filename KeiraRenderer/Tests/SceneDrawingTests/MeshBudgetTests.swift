// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import simd
import XCTest
@testable import SceneDrawing

final class MeshBudgetTests: XCTestCase {
    private let size = CGSize(width: 8, height: 8)
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    func testMeshMSAAResolvesCoverageAndPreservesAdditiveBackground() throws {
        try requireMeshOutput()
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        guard device.supportsTextureSampleCount(4) else { throw XCTSkip("Needs 4x MSAA") }
        let frame = CGSize(width: 32, height: 32)
        let full = CGRect(origin: .zero, size: frame)
        let plane = try SceneMesh.plane(size: CGSize(width: 12, height: 16), anchor: .zero)
        var model = matrix_identity_float4x4
        model.columns.3 = SIMD4(8.5, 8.5, 0, 1)
        let white = CIImage(color: .white).cropped(to: full)
        let background = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: full)
        var draw = MeshDraw(index: 0, transform: model, perspective: false, color: white, normals: nil,
                            emissive: nil, lighting: false, roughness: 0, metalness: 0, emission: 0,
                            reflection: 0, castsShadow: false)
        func pixels(_ samples: Int) throws -> [UInt8] {
            let pass = try MeshPass(meshes: [plane], samples: samples)
            let image = try pass.render([draw], size: frame, lights: [], background: background,
                                        ambient: .white, focalLength: 64)
            var result = [UInt8](repeating: 0, count: 32 * 32 * 4)
            context.render(image, toBitmap: &result, rowBytes: 32 * 4, bounds: full,
                           format: .RGBA8, colorSpace: nil)
            return result
        }
        func partialAlpha(_ bytes: [UInt8]) -> Int {
            stride(from: 3, to: bytes.count, by: 4).filter { (1...254).contains(bytes[$0]) }.count
        }
        let single = try pixels(1)
        let covered = try pixels(4)
        XCTAssertGreaterThan(partialAlpha(covered), partialAlpha(single))
        draw.additive = true
        let seeded = try pixels(4)
        XCTAssertEqual(Array(seeded.prefix(4)), [255, 0, 0, 255])
        XCTAssertTrue(stride(from: 1, to: seeded.count, by: 4).contains { seeded[$0] > 200 })
    }

    func testPuppetTargetsFollowPoseAndPreservePixelPlacement() throws {
        try requireMeshOutput()
        let frame = CGSize(width: 120, height: 96)
        let full = CGRect(origin: .zero, size: frame)
        let plane = try SceneMesh.plane(size: CGSize(width: 12, height: 16), anchor: .zero)
        let pass = try MeshPass(meshes: [plane])
        let white = CIImage(color: .white).cropped(to: full)
        var model = matrix_identity_float4x4
        model.columns.3 = SIMD4(41, 24, 0, 1)
        var draw = MeshDraw(index: 0, transform: model, perspective: false, color: white,
                            normals: nil, emissive: nil, lighting: false, roughness: 0,
                            metalness: 0, emission: 0, reflection: 0, castsShadow: false)
        func bytes(_ draw: MeshDraw) throws -> [UInt8] {
            let image = try pass.render([draw], size: frame, lights: [], background: white,
                                        ambient: .white, focalLength: 64)
            var result = [UInt8](repeating: 0, count: 120 * 96 * 4)
            context.render(image, toBitmap: &result, rowBytes: 120 * 4, bounds: full,
                           format: .RGBA8, colorSpace: nil)
            return result
        }
        let expected = try bytes(draw)
        XCTAssertTrue(expected.contains(255))
        draw.posedVertices = plane.vertices
        XCTAssertEqual(MeshPass.puppetBounds([draw], size: frame), CGRect(x: 38, y: 22, width: 18, height: 20))
        XCTAssertEqual(try bytes(draw), expected)
        draw.posedVertices?[0].position.x = -30
        XCTAssertEqual(MeshPass.puppetBounds([draw], size: frame).minX, 8)
        draw.additive = true
        XCTAssertEqual(MeshPass.puppetBounds([draw], size: frame), full)
    }

    private func sample(_ image: CIImage) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &result, rowBytes: 4, bounds: CGRect(x: 4, y: 4, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return result
    }

    private func composition(_ objects: [Object], savedValues: Bool = false) throws -> SceneComposition {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let white = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: white, to: directory.appendingPathComponent("base.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let pass: Object = ["shader": "genericimage4", "textures": ["base.png"], "blending": "translucent",
                            "depthtest": "disabled", "depthwrite": "disabled"]
        try JSONSerialization.data(withJSONObject: ["passes": [pass]])
            .write(to: directory.appendingPathComponent("plane.json"))
        let manifest = directory.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: ["objects": objects]).write(to: manifest)
        return try SceneComposition(archive: SceneArchive(manifestURL: manifest), useSavedScriptValues: savedValues)
    }

    func testEffectCheckpointStaysOutsideMeshesWhenSeparatorVanishes() throws {
        try requireMeshOutput()
        let tint: Object = ["file": "effects/tint/effect.json",
                            "passes": [["constantshadervalues": ["color": "1 1 1"]]]]
        let flat: Object = ["image": "base.png", "effects": [tint]]
        var a = flat, b = flat, separator = flat
        a["lighting"] = true
        b["lighting"] = true
        b["effects"] = [tint, tint, tint]
        separator["alpha"] = ["value": 1, "animation": ["frames": 20, "fps": 10, "mode": "mirror",
            "keyframes": [["frame": 0, "value": 1], ["frame": 10, "value": 0]]]]
        let scene = try composition(Array(repeating: flat, count: 29) + [a, separator, b] + Array(repeating: flat, count: 24))
        for time in [0.0, 1.0, 2.0] {
            XCTAssertEqual(try sample(scene.frame(at: time, size: size, pointer: nil)), [255, 255, 255, 255])
        }
    }

    func testHiddenVariantsAndSeparatorsDoNotConsumeMeshBatches() throws {
        try requireMeshOutput()
        var objects: [Object] = []
        for i in 0..<10 {
            if i > 0 {
                var flat: Object = ["image": "base.png", "blending": "screen"]
                if i == 1 { flat["alpha"] = 0 }
                objects.append(flat)
            }
            var mesh: Object = ["image": "base.png", "lighting": true, "color": "0 1 0"]
            if i == 4 { mesh["parent"] = 123 }
            objects.append(mesh)
        }
        objects.append(["id": 123, "empty": true, "visible": ["value": false, "user": "extra"]])
        let scene = try composition(objects)
        XCTAssertEqual(try sample(scene.frame(at: 0, size: size, pointer: nil)), [0, 255, 0, 255])
        XCTAssertThrowsError(try scene.update(properties: ["extra": "true"])) { error in
            guard case SceneDrawingError.budget("mesh passes") = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try sample(scene.frame(at: 1, size: size, pointer: nil)), [0, 255, 0, 255])
    }

    func testCoplanarBatchKeepsPaintOrderAndNeverMergesDifferentDepths() throws {
        try requireMeshOutput()
        let green: Object = ["image": "base.png", "lighting": true, "color": "0 1 0"]
        let barrier: Object = ["image": "base.png", "blending": "screen"]
        var objects: [Object] = [green]
        for _ in 0..<7 { objects.append(contentsOf: [barrier, green]) }
        objects.append(["image": "base.png", "color": "1 0 0"])
        objects.append(["image": "base.png", "lighting": true, "color": "0 0 1", "alpha": 0.5])
        let scene = try composition(objects)
        let color = try sample(scene.frame(at: 0, size: size, pointer: nil))
        XCTAssertEqual(Double(color[0]), 128, accuracy: 1)
        XCTAssertEqual(color[1], 0)
        XCTAssertEqual(Double(color[2]), 128, accuracy: 1)
        XCTAssertEqual(color[3], 255)
        objects[objects.count - 1]["origin"] = "4 4 -1"
        XCTAssertThrowsError(try composition(objects)) { error in
            guard case SceneDrawingError.budget("mesh passes") = error else { return XCTFail("\(error)") }
        }
    }

    func testDepthDisabledChildrenKeepTheirPositionAndPaintOrderAcrossBatches() throws {
        try requireMeshOutput()
        let plane: Object = ["image": "plane.json", "lighting": true, "color": "0 1 0", "origin": "4 4 3"]
        let flat: Object = ["image": "plane.json", "color": "1 0 0", "origin": "0 0 -1", "parent": 1]
        var objects: [Object] = [["id": 1, "empty": true, "origin": "4 4 0"]]
        for _ in 0..<10 { objects += [plane, flat] }
        let scene = try composition(objects)
        XCTAssertEqual(try sample(scene.frame(at: 0, size: size, pointer: nil)), [255, 0, 0, 255])
    }

    func testDenseMeshBatchesReleaseInputsOnlyAtPermanentSeparators() throws {
        try requireMeshOutput()
        let tint = ["file": "effects/tint/effect.json", "passes": [Object()]] as Object
        let mesh: Object = ["image": "base.png", "lighting": true, "effects": [tint]]
        let gap: Object = ["image": "base.png", "blending": "screen"]
        let batch = Array(repeating: mesh, count: 23)
        let copies = Array(repeating: ["image": "base.png", "castshadow": false, "size": "8 8"] as Object, count: 62)
        var records = batch + [gap] + batch + [gap] + batch + copies
        for i in records.indices { records[i]["id"] = i }
        let scene = try composition(records, savedValues: true)
        XCTAssertEqual(try sample(scene.frame(at: 0, size: size, pointer: nil))[3], 255)
        records[23]["alpha"] = 0
        XCTAssertThrowsError(try composition(records, savedValues: true))
    }

    func testProjectedUploadsRetainTheFinerOfTwoAdjacentMipLevels() {
        let full = CGSize(width: 3840, height: 2160)
        XCTAssertEqual(MeshPass.uploadSize(full, projected: CGSize(width: 640, height: 360)),
                       CGSize(width: 960, height: 540))
        XCTAssertEqual(MeshPass.uploadSize(full, projected: CGSize(width: 120, height: 1200)), full)
        XCTAssertEqual(MeshPass.uploadSize(full, projected: nil), full)
        XCTAssertEqual(MeshPass.uploadSize(full, projected: .zero), full)
    }

    func testPerspectiveUsesFlatColorOnlyForOneUnlitImageAtZeroDepth() throws {
        let plane: Object = ["image": "base.png", "perspective": true, "origin": "4 4 0"]
        let flat = try composition([plane])
        XCTAssertFalse(flat.requiresLinearColor)
        XCTAssertEqual(try sample(flat.frame(at: 0, size: size, pointer: nil)), [255, 255, 255, 255])
        for property in [["origin": "4 4 1"], ["angles": "0 20 0"], ["lighting": "1"]] {
            let changed = plane.merging(property) { _, new in new }
            XCTAssertTrue(try composition([changed]).requiresLinearColor)
        }
        XCTAssertTrue(try composition([plane, plane]).requiresLinearColor)
    }

    func testStackOfLargeProjectedTexturesCompactsButRetainsMapSamplingAndOrder() throws {
        try requireMeshOutput()
        let plane = try SceneMesh.plane(size: size, anchor: .zero)
        let pass = try MeshPass(meshes: [plane])
        let large = CGRect(x: 0, y: 0, width: 4096, height: 2160)
        func surface(_ color: CIColor) -> MeshDraw {
            MeshDraw(index: 0, transform: matrix_identity_float4x4, perspective: false,
                     color: CIImage(color: color).cropped(to: large), normals: nil, emissive: nil,
                     lighting: false, roughness: 0, metalness: 0, emission: 0, reflection: 0, castsShadow: false)
        }
        var front = surface(.blue)
        front.mask = CIImage(color: .white).cropped(to: large)
        let background = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
        let result = try pass.render([surface(.red), surface(.green), front], size: size, lights: [],
                                     background: background, ambient: .white, focalLength: 8)
        XCTAssertEqual(sample(result), [0, 0, 255, 255])
        let excessive = Array(repeating: front, count: 8)
        XCTAssertThrowsError(try pass.render(excessive, size: size, lights: [], background: background,
                                             ambient: .white, focalLength: 8)) { error in
            guard case SceneDrawingError.budget("model texture filtering") = error else { return XCTFail("\(error)") }
        }
    }
}
