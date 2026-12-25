// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class LayerColorBlendTests: XCTestCase {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let size = CGSize(width: 64, height: 32)

    private func scene(mode: Any, amount: Double = 1, copiesBackground: Bool = true,
                       count: Int = 1, overlaySize: String = "16 12", hdr: Bool = false) throws -> SceneComposition {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = CIImage(color: CIColor.white).cropped(to: CGRect(origin: .zero, size: size))
        try context.writePNGRepresentation(of: image, to: root.appendingPathComponent("white.png"),
                                           format: .RGBA8, colorSpace: colorSpace)
        let base: Object = ["image": "white.png", "size": "64 32", "color": "0 0 1"]
        let overlay: Object = ["image": "white.png", "size": overlaySize, "origin": "8 8",
                               "alignment": "bottomleft", "color": "1 0 0", "alpha": amount,
                               "copybackground": copiesBackground, "colorBlendMode": mode]
        var general: Object = ["orthogonalprojection": ["width": 64, "height": 32]]
        if hdr {
            general["bloomhdr"] = true
            general["bloom"] = false
        }
        let data: Object = ["objects": [base] + Array(repeating: overlay, count: count), "general": general]
        let url = root.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: data).write(to: url)
        return try SceneComposition(archive: SceneArchive(manifestURL: url))
    }

    private func sample(_ scene: SceneComposition, x: Int = 12, y: Int = 10) throws -> [UInt8] {
        let result = try scene.frame(at: 0, size: size, pointer: nil)
        XCTAssertEqual(result.extent, CGRect(origin: .zero, size: size))
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(result, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return bytes
    }

    func testScreenBlendsOnlyInsideTransformedImageWithLayerOpacity() throws {
        let screen = try scene(mode: 7, amount: 0.5)
        let overlap = try sample(screen)
        XCTAssertEqual(Int(overlap[0]), 128, accuracy: 2)
        XCTAssertEqual(Array(overlap.suffix(3)), [0, 255, 255])
        XCTAssertEqual(try sample(screen, x: 30), [0, 0, 255, 255])
        XCTAssertEqual(try sample(screen, y: 26), [0, 0, 255, 255])
    }

    func testSmallBlendTilesKeepPlacementAndDoNotConsumeFullFramePasses() throws {
        // HDR bypasses the SDR tile batch. The remaining graph still needs
        // to account for the pixels visited by the blend compute pass.
        let layer = try scene(mode: 7, amount: 0.5, overlaySize: "8 4", hdr: true)
        let full = try scene(mode: 7, amount: 0.5, hdr: true)
        let overlap = try sample(full)
        let outside = try sample(full, x: 30)
        XCTAssertNotEqual(overlap, outside)
        XCTAssertEqual(try sample(layer), overlap)
        XCTAssertEqual(try sample(layer, x: 7), outside)
        XCTAssertEqual(try sample(layer, x: 16), outside)
        XCTAssertEqual(try sample(layer, y: 12), outside)
        let graph = try scene(mode: 7, count: 26, overlaySize: "8 4", hdr: true)
        let hd = CGSize(width: 1920, height: 1080)
        XCTAssertEqual(try graph.frame(at: 0, size: hd, pointer: nil).extent.size, hd)
    }

    func testModesRebuildFromPropertiesAndInvalidUpdatesDoNotReplaceFrame() throws {
        let bound = try scene(mode: ["user": "mode", "value": 0], copiesBackground: false)
        XCTAssertTrue(bound.isStatic)
        XCTAssertEqual(try sample(bound), [255, 0, 0, 255])
        let modes: [(Int, [UInt8])] = [(2, [0, 0, 0, 255]), (7, [255, 0, 255, 255]), (15, [255, 0, 0, 255]),
                                      (20, [0, 0, 0, 255]), (31, [255, 0, 255, 255]), (32, [0, 0, 255, 255])]
        for (mode, expected) in modes {
            try bound.update(properties: ["mode": String(mode)])
            XCTAssertEqual(try sample(bound), expected, "mode \(mode)")
        }
        for invalid in ["-1", "33", "nan", "0.5"] {
            XCTAssertThrowsError(try bound.update(properties: ["mode": invalid]))
            XCTAssertEqual(try sample(bound), [0, 0, 255, 255])
        }
    }
}

extension LayerColorBlendTests {
    func testWorkLimitOnlyRetriesScalablePixelBudgets() throws {
        let hd = CGSize(width: 1920, height: 1080)
        let next = CGSize(width: 1536, height: 864)
        for key in ["framebuffer memory", "effect textures", "particle fill", "model texture samples"] {
            let error = SceneDrawingError.budget(key)
            XCTAssertEqual(SceneComposition.smallerSurface(hd, after: error), next)
            let display = CGSize(width: 3600, height: 2338)
            let coarse = try XCTUnwrap(SceneComposition.smallerSurface(display, after: error))
            let finer = try XCTUnwrap(SceneComposition.smallerSurface(coarse, after: error))
            XCTAssertEqual(finer.width, 1800)
            XCTAssertEqual(finer.height, 1168)
            XCTAssertNil(SceneComposition.smallerSurface(CGSize(width: 960, height: 540), after: error))
            var size = CGSize(width: 8192, height: 4096)
            for _ in 0..<7 {
                guard let reduced = SceneComposition.smallerSurface(size, after: error) else { break }
                XCTAssertLessThan(reduced.width, size.width)
                size = reduced
            }
            XCTAssertNil(SceneComposition.smallerSurface(size, after: error))
        }
        for key in ["objects", "layer effects", "SceneScript execution", "text memory", "surface",
                    "particle simulation", "particle batches", "active particles",
                    "model texture size", "model texture filtering"] {
            XCTAssertNil(SceneComposition.smallerSurface(hd, after: SceneDrawingError.budget(key)))
        }
        XCTAssertNil(SceneComposition.smallerSurface(hd, after: SceneDrawingError.invalid("effect textures")))
    }

    func testPresentationCanFitManyBlendLayersWithoutChangingExactFrameContract() throws {
        let graph = try scene(mode: ["user": "mode", "value": 7], count: 26)
        let size = CGSize(width: 1920, height: 1080)
        XCTAssertThrowsError(try graph.frame(at: 0, size: size, pointer: nil)) { error in
            guard case SceneDrawingError.budget("framebuffer memory") = error else {
                return XCTFail("Unexpected failure \(error)")
            }
        }
        let image = try graph.frame(at: 0, size: size, pointer: nil, fitWorkingSet: true)
        XCTAssertEqual(image.extent.size, CGSize(width: 1536, height: 864))
        XCTAssertTrue(try graph.frame(at: 1, size: size, pointer: nil, fitWorkingSet: true) === image)
        XCTAssertThrowsError(try graph.frame(at: 2, size: size, pointer: nil))
        try graph.update(properties: ["mode": "0"])
        let resized = try graph.frame(at: 3, size: size, pointer: nil, fitWorkingSet: true)
        XCTAssertEqual(resized.extent.size, size)
    }
}
