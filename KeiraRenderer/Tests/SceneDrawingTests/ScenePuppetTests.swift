// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import simd
import XCTest
@testable import SceneDrawing

/// A hand-authored triangle. Its base follows the root, its right corner
/// follows a child, and its upper corner is influenced equally by both.
private struct PuppetFixture {
    var data = Data()
    var vertexStart = 0
    var indexStart = 0
    var skeletonEnd = 0
    var parentOffset = 0
    var animationStart = 0
    var firstSample = 0

    mutating func word(_ value: Int) {
        var number = UInt32(truncatingIfNeeded: value).littleEndian
        withUnsafeBytes(of: &number) { data.append(contentsOf: $0) }
    }

    mutating func change(_ offset: Int, to value: Int) {
        var number = UInt32(truncatingIfNeeded: value).littleEndian
        withUnsafeBytes(of: &number) { data.replaceSubrange(offset..<(offset + 4), with: $0) }
    }

    mutating func floats(_ values: [Float]) { for x in values { word(Int(x.bitPattern)) } }
    mutating func text(_ value: String) { data.append(contentsOf: value.utf8); data.append(0) }

    init(twoSurfaces: Bool) {
        text("MDLV0014")
        word(39) // position, normal, tangent and two UV sets
        word(2)
        word(twoSurfaces ? 2 : 1)
        for part in 0..<(twoSurfaces ? 2 : 1) {
            text(part == 0 ? "materials/red.json" : "materials/baked.json")
            text(part == 0 ? "materials/baked.json" : "materials/red.json")
            word(0)
            word(3 * 56)
            for i in 0..<3 {
                floats([Float(part * 6 + (i == 1 ? 4 : 0)), i == 2 ? 4 : 0, 0])
                floats([0, 0, 1, 1, 0, 0, 1])
                floats([0.25, 0.5, 0.75, 0.5])
            }
            word(6)
            data.append(contentsOf: [0, 0, 1, 0, 2, 0])
        }
        data.append(0)
    }

    init(version: Int = 13, mode: String = "loop", rotate: Bool = false, channels: Int = 0,
         path: String = "materials/triangle.json", attachments: [String] = [], quad: Bool = false, singleRange: Bool = false) {
        let rig = version != 4
        text(String(format: "MDLV%04d", version))
        word(rig ? 0x01800009 : 9)
        word(1)
        word(1)
        text(path)
        word(channels)
        if version >= 17 { floats([0, 0, 0, 4, 4, 0]) }
        if version >= 16 { word(version >= 17 ? 0x0180000f : 0x01800009) }
        let points = quad ? 4 : 3
        word(points * (version >= 17 ? 80 : rig ? 52 : 20))
        vertexStart = data.count
        for i in 0..<points {
            let x: Float = i.isMultiple(of: 2) ? 0 : 4
            let y: Float = i >= 2 ? 4 : 0
            floats([x, y, 0])
            if version >= 17 { floats([0, 0, 1, 1, 0, 0, 1]) }
            if rig {
                word(0)
                word(1)
                word(0)
                word(0)
                let weight: Float = i == 2 ? 0.5 : Float(min(i, 1))
                floats([1 - weight, weight, 0, 0])
            }
            floats([x / 4, 1 - y / 4])
        }
        word(quad ? 12 : 6)
        indexStart = data.count
        data.append(contentsOf: [0, 0, 1, 0, 2, 0])
        if quad { data.append(contentsOf: [2, 0, 1, 0, 3, 0]) }
        guard rig else { return }
        if version >= 21 {
            data.append(contentsOf: [0, 1])
            if singleRange {
                word(16)
                word(0); word(0); word(0); word(3)
            } else {
                word(32)
                for _ in 0..<8 { word(0) }
            }
            if version >= 23 { word(0) }
        }
        let s = version >= 23 ? 4 : version >= 21 ? 3 : version >= 14 ? 2 : 1
        text(String(format: "MDLS%04d", s))
        skeletonEnd = data.count
        word(0)
        word(2)
        for joint in 0..<2 {
            text(joint == 0 ? "root" : "tip")
            word(1)
            parentOffset = data.count
            word(joint - 1)
            word(64)
            floats([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, Float(joint * 2), 0, 0, 1])
            text("")
        }
        change(skeletonEnd, to: data.count)
        if !attachments.isEmpty {
            text("MDAT0001")
            let stop = data.count
            word(0)
            data.append(contentsOf: [UInt8(attachments.count), 0])
            for name in attachments {
                data.append(contentsOf: [1, 0])
                text(name)
                floats([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 6, 0, 0, 1])
            }
            change(stop, to: data.count)
        }
        animationStart = data.count
        let a = [13: 1, 14: 2, 16: 3, 17: 4, 19: 5][version] ?? 6
        text(String(format: "MDLA%04d", a))
        let end = data.count
        word(0)
        word(1)
        word(71)
        word(0)
        text("bounce")
        text(mode)
        floats([1])
        word(1)
        word(0)
        word(2)
        for joint in 0..<2 {
            word(0)
            word(72)
            if joint == 0 { firstSample = data.count }
            floats([Float(joint * 2), 0, 0, 0, 0, 0, 1, 1, 1])
            let angle: Float = rotate && joint == 1 ? .pi / 2 : 0
            floats([2, Float(joint * 2), 0, 0, 0, angle, 1, 1, 1])
        }
        data.append(Data(repeating: 0, count: [0, 4, 4, 9, 10, 34, 35][a]))
        if channels != 0 {
            data[data.count - 5] = 1
            for _ in 0..<2 {
                word(8)
                floats([1, 0])
                word(0)
            }
        }
        change(end, to: data.count)
        data.append(0)
    }
}

final class ScenePuppetTests: XCTestCase {
    private func puppet(_ fixture: PuppetFixture, layers: [Object] = [["animation": 71]],
                        properties: [String: String] = [:]) throws -> ScenePuppet {
        try ScenePuppet(data: fixture.data, object: ["animationlayers": layers], bindings: Bindings(properties))
    }

    func testStaticModelAndRigWithoutAnimationReference() throws {
        let model = try puppet(PuppetFixture(version: 4), layers: [])
        XCTAssertTrue(model.isStatic)
        XCTAssertFalse(model.isRigged)
        XCTAssertEqual(model.material, "materials/triangle.json")
        XCTAssertEqual(model.mesh.vertices[2].uv.y, 1)
        let rig = try puppet(PuppetFixture(), layers: [])
        XCTAssertTrue(rig.isRigged)
        XCTAssertTrue(rig.isStatic)
        XCTAssertEqual(try rig.vertices(at: 1).map(\.position), model.mesh.vertices.map(\.position))
    }

    func testSkinnedLayoutsSampleParentChildAndMixedWeights() throws {
        for version in [13, 14, 16, 17, 19, 21, 23] {
            let model = try puppet(PuppetFixture(version: version))
            XCTAssertFalse(model.isStatic)
            XCTAssertEqual(model.mesh.vertices.count, 3)
            let points = try model.vertices(at: 0.5).map(\.point)
            XCTAssertEqual(points, [SIMD3(1, 0, 0), SIMD3(5, 1, 0), SIMD3(1, 4.5, 0)])
            XCTAssertEqual(try model.vertices(at: 3.5).map(\.point), points)
            XCTAssertEqual(try model.vertices(at: 0).map(\.position), model.mesh.vertices.map(\.position))
        }
    }

    func testSingleDrawRangeStillValidatesEveryVertexJoint() throws {
        var rig = PuppetFixture(version: 23, singleRange: true)
        XCTAssertNoThrow(try puppet(rig))
        rig.change(rig.vertexStart + 40, to: 2)
        XCTAssertThrowsError(try puppet(rig))
    }

    func testRotationAroundLocalPivotAndSinglePlaybackEndpoint() throws {
        let model = try puppet(PuppetFixture(mode: "single", rotate: true))
        let child = try model.vertices(at: 7)[1].point
        XCTAssertEqual(child.x, 4, accuracy: 0.0001)
        XCTAssertEqual(child.y, 4, accuracy: 0.0001)
        XCTAssertEqual(try model.vertices(at: -1)[1].point, SIMD3(4, 0, 0))
        XCTAssertThrowsError(try model.vertices(at: .infinity))
    }

    func testAdditiveClipsSharePlacementAndAccumulateMotion() throws {
        var fixture = PuppetFixture()
        fixture.change(fixture.firstSample, to: Int(Float(10).bitPattern))
        fixture.change(fixture.firstSample + 36, to: Int(Float(12).bitPattern))
        let clip: Object = ["animation": 71, "additive": true]
        let combined = try puppet(fixture, layers: [clip, clip])
        XCTAssertEqual(try combined.vertices(at: 0)[0].point.x, 10)
        XCTAssertEqual(try combined.vertices(at: 0.5)[0].point.x, 12)
    }

    func testExcludedBonesAndRepeatedSetupKeysDoNotResetEarlierAnimation() throws {
        var fixture = PuppetFixture()
        let end = fixture.animationStart + 9
        let original = end + 8
        let second = fixture.data.count - 1
        let copy = fixture.data[original..<second]
        fixture.data.insert(contentsOf: copy, at: second)
        fixture.change(end, to: fixture.data.count - 1)
        fixture.change(end + 4, to: 2)
        fixture.change(second, to: 72)
        let root = second + fixture.firstSample - original
        fixture.change(root - 8, to: 1) // excluded, despite a full set of poses
        fixture.change(root, to: Int(Float(30).bitPattern))
        let child = root + 80
        fixture.change(child + 36 + 4, to: 0) // hold the first child pose
        let layers: [Object] = [["animation": 71], ["animation": 72]]
        let combined = try puppet(fixture, layers: layers)
        XCTAssertEqual(try combined.vertices(at: 0.5)[1].point, SIMD3(5, 1, 0))

        // A different held position must still override the moving joint.
        for frame in 0...1 {
            fixture.change(child + frame * 36 + 4, to: Int(Float(-2).bitPattern))
        }
        XCTAssertEqual(try puppet(fixture, layers: layers).vertices(at: 0.5)[1].point, SIMD3(5, -2, 0))
        fixture.change(root, to: Int(Float.nan.bitPattern))
        XCTAssertThrowsError(try puppet(fixture, layers: layers))
    }

    func testAttachmentUsesBoneWorldSpaceIncludingRestPositionAndRotation() throws {
        let fixture = PuppetFixture(mode: "single", rotate: true, attachments: ["pin"])
        let model = try puppet(fixture)
        let rest = try model.attachment("pin", in: model.pose(at: 0))
        XCTAssertEqual(rest.columns.3, SIMD4(8, 0, 0, 1))
        let end = try model.attachment("pin", in: model.pose(at: 1))
        XCTAssertEqual(end.columns.3.x, 4, accuracy: 0.001)
        XCTAssertEqual(end.columns.3.y, 8, accuracy: 0.001)
        XCTAssertEqual(end.columns.0.y, 1, accuracy: 0.001)
        let stationary = try puppet(fixture, layers: [])
        XCTAssertEqual(try stationary.attachment("pin", in: stationary.pose(at: 1)).columns.3, rest.columns.3)
        XCTAssertThrowsError(try model.attachment("missing", in: model.pose(at: 1)))
    }

    func testMalformedAttachmentBlocksAreRejected() throws {
        XCTAssertThrowsError(try puppet(PuppetFixture(attachments: ["pin", "pin"])))
        XCTAssertThrowsError(try puppet(PuppetFixture(attachments: [""])))
        let fixture = PuppetFixture(attachments: ["pin"])
        let start = try XCTUnwrap(fixture.data.range(of: Data("MDAT0001".utf8))).lowerBound
        for (offset, value) in [(start + 13, 255), (start + 15, 2), (fixture.animationStart - 1, 0)] {
            var malformed = fixture
            malformed.data[offset] = UInt8(value)
            XCTAssertThrowsError(try puppet(malformed))
        }
    }

    func testAnimationBindingsAndAdditiveBlending() throws {
        let layer: Object = ["animation": 71, "rate": ["user": "speed", "value": 1], "blend": 0.5]
        let additive: Object = ["animation": 71, "additive": true, "blend": 0.25]
        let model = try puppet(PuppetFixture(mode: "mirror"), layers: [layer, additive], properties: ["speed": "2"])
        XCTAssertEqual(try model.vertices(at: 0.75)[0].point.x, 0.875, accuracy: 0.001)
        let hidden = try puppet(PuppetFixture(), layers: [["visible": false, "animation": 0]])
        XCTAssertTrue(hidden.isStatic)
        XCTAssertThrowsError(try puppet(PuppetFixture(), layers: [["animation": 72]]))
    }

    func testBoneOpacityAndUnsupportedActiveChannels() throws {
        let model = try puppet(PuppetFixture(version: 16, mode: "single", channels: 4))
        XCTAssertEqual(try model.vertices(at: 0)[0].normal.w, 0)
        XCTAssertEqual(try model.vertices(at: 0.5)[1].normal.w, 0.5)
        XCTAssertEqual(try model.vertices(at: 1)[2].normal.w, 1)
        let active = PuppetFixture(version: 23, channels: 8)
        XCTAssertThrowsError(try puppet(active)) {
            guard case SceneDrawingError.unsupported("active auxiliary puppet channel") = $0 else {
                return XCTFail("Unexpected error \($0)")
            }
        }
    }

    func testMalformedDimensionsReferencesAndTruncationAreRejected() throws {
        let good = PuppetFixture()
        for (offset, value) in [(good.vertexStart - 4, -1), (good.vertexStart, Int(Float.nan.bitPattern)),
                                (good.vertexStart + 12, 2), (good.vertexStart + 28, 0),
                                (good.indexStart, 3), (good.skeletonEnd, 0), (good.skeletonEnd + 4, 20_000),
                                (good.parentOffset, 1), (good.animationStart + 9, -1),
                                (good.firstSample - 4, 24), (good.firstSample, Int(Float.infinity.bitPattern))] {
            var fixture = good
            fixture.change(offset, to: value)
            XCTAssertThrowsError(try puppet(fixture), "offset \(offset)")
        }
        for n in [0, 1, 9, 20, good.vertexStart, good.indexStart, good.parentOffset, good.data.count - 2] {
            var fixture = good
            fixture.data = Data(good.data.prefix(n))
            XCTAssertThrowsError(try puppet(fixture))
        }
        XCTAssertThrowsError(try puppet(PuppetFixture(path: "materials/../escape.json")))
        XCTAssertThrowsError(try puppet(PuppetFixture(mode: "unknown")))
    }

    func testMetalDrawMovesAndRestoresBindMesh() throws {
        try requireMeshOutput()
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let model = try puppet(PuppetFixture(version: 16, mode: "single", channels: 4))
        let pass = try MeshPass(meshes: [model.mesh])
        let context = CIContext(mtlDevice: device)
        let viewport = CGSize(width: 24, height: 24)
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(origin: .zero, size: viewport))
        var draw = MeshDraw(index: 0, transform: simd_float4x4(diagonal: SIMD4(3, 3, 1, 1)),
                            perspective: false, color: red, normals: nil, emissive: nil, lighting: false,
                            roughness: 0, metalness: 0, emission: 0, reflection: 0, castsShadow: false)
        func sample(_ draw: MeshDraw, x: Int = 2) throws -> UInt8 {
            let image = try pass.render([draw], size: viewport, lights: [], background: red,
                                        ambient: .white, focalLength: 100)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: 2, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return pixel[0]
        }
        XCTAssertGreaterThan(try sample(draw), 240)
        draw.posedVertices = try model.vertices(at: 0.5)
        XCTAssertEqual(Double(try sample(draw, x: 5)), 128, accuracy: 2)
        draw.posedVertices = try model.vertices(at: 1)
        XCTAssertEqual(try sample(draw), 0)
        draw.posedVertices = nil
        XCTAssertGreaterThan(try sample(draw), 240)
        draw.posedVertices = []
        XCTAssertThrowsError(try sample(draw))
        draw.posedVertices = nil
        draw.vertexRange = 0..<6
        XCTAssertThrowsError(try sample(draw))
    }

    func testIndexedPuppetMatchesExpandedAnimationAndRejectsWrongPoseSize() throws {
        try requireMeshOutput()
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let model = try puppet(PuppetFixture(version: 16, mode: "single", channels: 4, quad: true))
        let indexed = try MeshPass(meshes: [model.mesh], puppets: [model])
        let expanded = try MeshPass(meshes: [model.mesh])
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        let context = CIContext(mtlDevice: device)
        let red = CIImage(color: .red).cropped(to: bounds)
        var draw = MeshDraw(index: 0, transform: simd_float4x4(diagonal: SIMD4(3, 3, 1, 1)),
                            perspective: false, color: red, normals: nil, emissive: nil, lighting: false,
                            roughness: 0, metalness: 0, emission: 0, reflection: 0, castsShadow: false)
        func pixels(_ pass: MeshPass) throws -> [UInt8] {
            let image = try pass.render([draw], size: bounds.size, lights: [], background: red,
                                        ambient: .white, focalLength: 100)
            var bytes = [UInt8](repeating: 0, count: 32 * 32 * 4)
            context.render(image, toBitmap: &bytes, rowBytes: 32 * 4, bounds: bounds, format: .RGBA8, colorSpace: nil)
            return bytes
        }
        for time in [0.5, 0.125, 0.875] {
            let pose = try model.pose(at: time)
            draw.posedVertices = try model.vertices(in: pose)
            XCTAssertEqual(draw.posedVertices?.count, 6)
            let reference = try pixels(expanded)
            XCTAssertTrue(reference.contains(where: { $0 > 0 }))
            draw.posedVertices = try model.vertices(in: pose, indexed: true)
            XCTAssertEqual(draw.posedVertices?.count, 4)
            XCTAssertEqual(try pixels(indexed), reference)
        }
        draw.posedVertices = model.mesh.vertices
        XCTAssertThrowsError(try pixels(indexed))
    }

    func testStaticMaterialRangesSkinSelectionAndSecondaryUVLighting() throws {
        try requireMeshOutput()
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let fixture = PuppetFixture(twoSurfaces: true)
        let model = try puppet(fixture, layers: [])
        XCTAssertEqual(model.surfaces.map(\.range), [0..<3, 3..<6])
        XCTAssertEqual(model.mesh.vertices[3].position.x, 6)
        XCTAssertThrowsError(try ScenePuppet(data: fixture.data, object: ["skin": 2], bindings: Bindings([:])))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("materials"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func write(_ object: Object, _ path: String) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: directory.appendingPathComponent(path))
        }
        let context = CIContext(mtlDevice: device)
        let size = CGSize(width: 24, height: 24)
        let bounds = CGRect(origin: .zero, size: size)
        let red = CIImage(color: .red).cropped(to: bounds)
        let right = CGRect(x: 12, y: 0, width: 12, height: 24)
        let map = CIImage(color: .blue).cropped(to: right).composited(over: red)
        let white = CIImage(color: .white).cropped(to: bounds)
        for (name, image) in [("red", red), ("white", white), ("map", map)] {
            try context.writePNGRepresentation(of: image, to: directory.appendingPathComponent(name + ".png"),
                                               format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        }
        try fixture.data.write(to: directory.appendingPathComponent("shape.mdl"))
        try write(["passes": [["shader": "genericimage4", "textures": ["red.png"]]]], "materials/red.json")
        let pass: Object = ["shader": "generic", "textures": ["white.png", "map.png"],
                            "combos": ["lightmap": 1], "constantshadervalues": ["Metal": 0, "Rough": 0.4]]
        try write(["passes": [pass]], "materials/baked.json")
        let layer: Object = ["model": "shape.mdl", "origin": "3 3 0", "skin": ["user": "skin", "value": 0]]
        let general: Object = ["orthogonalprojection": ["width": 24, "height": 24], "ambientcolor": "0 0 0"]
        try write(["objects": [layer], "general": general], "scene.json")
        func load() throws -> SceneComposition {
            try SceneComposition(archive: SceneArchive(manifestURL: directory.appendingPathComponent("scene.json")))
        }
        var scene = try load()
        func pixel(_ x: Int) throws -> [UInt8] {
            let frame = try scene.frame(at: 0, size: size, pointer: nil)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(frame, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: 3, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return pixel
        }
        XCTAssertEqual(try pixel(3), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(9), [0, 0, 255, 255])
        try scene.update(properties: ["skin": "1"])
        XCTAssertEqual(try pixel(3), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(9), [255, 0, 0, 255])

        // Only the first surface adds to the green canvas. The second
        // switches back to normal blending in the same depth pass.
        let glow: Object = ["shader": "genericimage4", "textures": ["red.png"], "blending": "additive"]
        try write(["passes": [glow]], "materials/red.json")
        var backdrop = general
        backdrop["clearcolor"] = "0 1 0"
        try write(["objects": [layer], "general": backdrop], "scene.json")
        scene = try load()
        XCTAssertEqual(try pixel(3), [255, 255, 0, 255])
        XCTAssertEqual(try pixel(9), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(18), [0, 255, 0, 255])
        var override = layer
        override["blending"] = "additive"
        try write(["objects": [override], "general": backdrop], "scene.json")
        scene = try load()
        XCTAssertEqual(try pixel(9), [0, 255, 255, 255])
        override["blending"] = "screen"
        try write(["objects": [override], "general": backdrop], "scene.json")
        XCTAssertThrowsError(try load())
    }

    func testScriptedBoneDragAndDelayedImpulseMoveTheSkinnedImage() throws {
        try requireMeshOutput()
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("materials"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func write(_ object: Object, _ path: String) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: directory.appendingPathComponent(path))
        }
        let context = CIContext(mtlDevice: device)
        let size = CGSize(width: 24, height: 24)
        let image = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: image, to: directory.appendingPathComponent("triangle.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        try PuppetFixture(version: 23, quad: true).data.write(to: directory.appendingPathComponent("rig.mdl"))
        let material = "materials/triangle.json"
        try write(["passes": [["shader": "genericimage4", "textures": ["triangle.png"]]]], material)
        try write(["puppet": "rig.mdl", "material": material], "model.json")
        let script = """
        var bone = -1;
        var drag = false;
        export function init() { bone = thisLayer.getBoneIndex('root'); }
        export function cursorDown() { drag = true; }
        export function cursorUp() {
            drag = false;
            var index = bone;
            engine.setTimeout(function () {
                thisLayer.applyBonePhysicsImpulse(index, new Vec3(160, 0, 0));
            }, 100);
        }
        export function update(value) {
            if (drag && thisLayer.getBoneCount() == 2) {
                const m = thisLayer.getBoneTransform(bone);
                thisLayer.setBoneTransform(bone, m.translation(input.cursorWorldPosition));
            }
            return value;
        }
        """
        let layer: Object = ["id": 42, "image": "model.json", "origin": "8 8 0", "size": "24 24",
                             "visible": ["script": script, "value": true]]
        let general: Object = ["orthogonalprojection": ["width": 24, "height": 24], "clearcolor": "0 0 0"]
        try write(["objects": [layer], "general": general], "scene.json")
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: directory.appendingPathComponent("scene.json")),
                                         sceneScriptEnabled: true)
        func red(_ time: Double, _ x: Int, down: Bool = false) throws -> UInt8 {
            let frame = try scene.frame(at: time, size: size, pointer: CGPoint(x: 14.0 / 24, y: 16.0 / 24),
                                        pointerDown: down)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(frame, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: 9, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return pixel[0]
        }
        XCTAssertEqual(try red(0, 9), 255)
        XCTAssertEqual(try red(0.1, 15, down: true), 255)
        XCTAssertEqual(try red(0.2, 9), 255)
        XCTAssertEqual(try red(0.25, 15), 0)
        XCTAssertEqual(try red(0.4, 15), 0) // Timer fires on this tick.
        XCTAssertEqual(try red(0.5, 15), 255)
        XCTAssertEqual(try red(0, 9), 255)
        XCTAssertEqual(try red(0.4, 15), 0)
        XCTAssertEqual(scene.disabledScriptCount, 0)
    }

    func testPuppetImageDescriptorUsesLayerSpaceAndAuthoredAnimation() throws {
        try requireMeshOutput()
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires Metal") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("materials"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func write(_ object: Object, _ path: String) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: directory.appendingPathComponent(path))
        }
        let prefix = "materials/triangle.json"
        let context = CIContext(mtlDevice: device)
        let size = CGSize(width: 24, height: 24)
        let image = CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: image, to: directory.appendingPathComponent("triangle.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        let fixture = PuppetFixture(version: 23, mode: "single", attachments: ["pin"])
        try fixture.data.write(to: directory.appendingPathComponent("rig.mdl"))
        try write(["passes": [["shader": "genericimage4", "textures": ["triangle.png"]]]], prefix)
        try write(["puppet": "rig.mdl", "material": prefix], "model.json")
        let layer: Object = ["id": 42, "image": "model.json", "origin": "3 3 0", "size": "24 24",
                             "animationlayers": [["animation": 71]]]
        var child: Object = ["image": "triangle.png", "parent": 42, "attachment": "pin",
                             "origin": "1 3 0", "size": "2 2"]
        let general: Object = ["orthogonalprojection": ["width": 24, "height": 24], "clearcolor": "0 0 0"]
        try write(["objects": [child, layer], "general": general], "scene.json")
        let scene = try SceneComposition(archive: SceneArchive(manifestURL: directory.appendingPathComponent("scene.json")))
        XCTAssertFalse(scene.isStatic)
        XCTAssertFalse(scene.requiresLinearColor)
        var lit = layer
        lit["lighting"] = true
        try write(["objects": [child, lit], "general": general], "scene.json")
        let illuminated = try SceneComposition(archive: SceneArchive(manifestURL: directory.appendingPathComponent("scene.json")))
        XCTAssertTrue(illuminated.requiresLinearColor)
        func red(_ time: Double, x: Int = 3, y: Int = 3, from variant: SceneComposition? = nil) throws -> UInt8 {
            let frame = try (variant ?? scene).frame(at: time, size: size, pointer: nil)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(frame, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return pixel[0]
        }
        XCTAssertEqual(try red(0), 255)
        XCTAssertEqual(try red(1), 0)
        XCTAssertEqual(try red(0), 255)
        XCTAssertEqual(try red(0, x: 12, y: 6), 255)
        XCTAssertEqual(try red(1, x: 12, y: 6), 0)
        XCTAssertEqual(try red(1, x: 14, y: 8), 255)
        // The rig can be a transparent control image. Hidden variants
        // still suppress the entire attachment tree.
        for visible in [true, false] {
            var helper = layer
            helper["alpha"] = 0
            helper["visible"] = visible
            // Keep the hidden variant drawable away from the sampled pixels.
            let marker: Object = ["image": "triangle.png", "origin": "21 21 0", "size": "2 2"]
            try write(["objects": [marker, child, helper], "general": general], "scene.json")
            let variant = try SceneComposition(archive: SceneArchive(manifestURL: directory.appendingPathComponent("scene.json")))
            XCTAssertEqual(try red(0, from: variant), 0)
            XCTAssertEqual(try red(0, x: 12, y: 6, from: variant), visible ? 255 : 0)
            XCTAssertEqual(try red(1, x: 14, y: 8, from: variant), visible ? 255 : 0)
        }
        child["attachment"] = "absent"
        try write(["objects": [child, layer], "general": general], "scene.json")
        let broken = try SceneArchive(manifestURL: directory.appendingPathComponent("scene.json"))
        XCTAssertThrowsError(try SceneComposition(archive: broken))
    }
}
