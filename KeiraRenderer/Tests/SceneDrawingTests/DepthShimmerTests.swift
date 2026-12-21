// SPDX-License-Identifier: MIT
import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class DepthShimmerTests: XCTestCase {
    private let box = CGRect(x: 0, y: 0, width: 32, height: 16)
    private let context = CIContext()

    private func resources() throws -> SceneResources {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let scene = folder.appending(path: "scene.json")
        try Data("{}".utf8).write(to: scene)
        let black = CIImage(color: .black).cropped(to: box)
        let near = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 12, height: 16))
        let mid = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 12, y: 0, width: 8, height: 16))
        let depth = near.composited(over: mid.composited(over: black))
        for (file, image) in [("depth.png", depth), ("mask.png", black)] {
            try context.writePNGRepresentation(of: image, to: folder.appending(path: file), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        }
        return try SceneResources(SceneArchive(manifestURL: scene))
    }

    private func effect(_ settings: Object, masked: Bool = false) throws -> LayerEffect {
        var textures: [Any] = [NSNull(), "depth.png"]
        if masked { textures.append("mask.png") }
        var values: Object = ["speed": 1, "width": 0.2, "color": "1 0 0", "delay": 1]
        values.merge(settings) { _, replacement in replacement }
        let pass: Object = ["textures": textures, "constantshadervalues": values]
        let spec: Object = ["file": "effects/depthshimmer/effect.json", "passes": [pass]]
        return try XCTUnwrap(LayerEffect(spec, bindings: Bindings([:]), resources: resources()))
    }

    private func red(_ layer: LayerEffect, _ time: Double, _ x: Int, _ y: Int = 8) throws -> Int {
        let input = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25)).cropped(to: box)
        let image = try layer.apply(to: input, time: time, canvas: input)
        var rgba = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertEqual(Int(rgba[1]), 64, accuracy: 2)
        XCTAssertEqual(rgba[3], 255)
        return Int(rgba[0])
    }

    func testSweepFollowsDepthAndReversesWithRange() throws {
        let layer = try effect([:])
        XCTAssertGreaterThan(try red(layer, 0, 5), 112)
        XCTAssertLessThan(try red(layer, 0, 26), 70)
        XCTAssertGreaterThan(try red(layer, 0.5, 16), 112)
        XCTAssertGreaterThan(try red(layer, 0.98, 26), 112)
        XCTAssertLessThan(try red(layer, 1.25, 26), 70)
        XCTAssertGreaterThan(try red(layer, 2, 5), 112)
        let reversed = try effect(["depthstart": 0, "depthend": 1])
        XCTAssertGreaterThan(try red(reversed, 0, 26), 112)
        XCTAssertLessThan(try red(reversed, 0, 5), 70)
    }

    func testGranularityMaskFadesAndDegenerateRange() throws {
        let pair = try effect(["granularity": 2, "fadesides": 0.25, "fadetop": 0.5])
        XCTAssertGreaterThan(try red(pair, 0, 16), 112)
        XCTAssertLessThan(try red(pair, 0, 0), 70)
        XCTAssertLessThan(try red(pair, 0, 16, 15), 70)
        XCTAssertLessThan(try red(effect([:], masked: true), 0, 5), 70)
        XCTAssertLessThan(try red(effect(["depthstart": 1, "depthend": 1]), 0, 5), 70)
    }

    func testRejectsUnboundedOrMissingLayouts() throws {
        let bindings = try Bindings([:])
        let pass: Object = ["textures": [NSNull(), "depth.png"]]
        XCTAssertThrowsError(try DepthShimmer.validate([pass, pass], bindings: bindings))
        XCTAssertThrowsError(try DepthShimmer.validate([[:]], bindings: bindings))
        XCTAssertThrowsError(try DepthShimmer.validate([["textures": [NSNull(), "depth.png"],
                                                       "combos": ["BLENDMODE": 33]]], bindings: bindings))
    }
}
