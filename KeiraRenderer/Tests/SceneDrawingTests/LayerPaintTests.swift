// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class LayerPaintTests: XCTestCase {
    private let space = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    private lazy var context = CIContext(options: [.workingColorSpace: space, .cacheIntermediates: false])
    private let bounds = CGRect(x: 0, y: 0, width: 48, height: 16)

    private func resources() throws -> SceneResources {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: manifest)
        // Vary only red so luminance and coverage masks give different results.
        var mask = CIImage(color: .black).cropped(to: bounds)
        for (index, red) in [0.5, 1.0].enumerated() {
            let stripe = CGRect(x: (index + 1) * 16, y: 0, width: 16, height: 16)
            let color = CIColor(red: red, green: 0, blue: 0, alpha: 1, colorSpace: space)!
            mask = CIImage(color: color).cropped(to: stripe).composited(over: mask)
        }
        try context.writePNGRepresentation(of: mask, to: root.appendingPathComponent("mask.png"),
                                           format: .RGBA8, colorSpace: space)
        return try SceneResources(SceneArchive(manifestURL: manifest))
    }

    private func check(_ name: String, alpha: Double? = nil, mode: Int? = nil, expected: [[Int]],
                       file: StaticString = #filePath, line: UInt = #line) throws {
        let resources = try resources()
        var parameters = Object()
        if let alpha { parameters["alpha"] = alpha }
        if name == "tint" { parameters["color"] = "1 0 0" }
        var pass: Object = ["textures": [NSNull(), "mask.png"], "constantshadervalues": parameters]
        if let mode { pass["combos"] = ["BLENDMODE": mode] }
        let paint: Object = ["file": "effects/\(name)/effect.json", "passes": [pass]]
        let identity: Object = ["file": "effects/scroll/effect.json", "passes": [["constantshadervalues": ["speedx": 0]]]]
        let inputColor = CIColor(red: 0.125, green: 0.25, blue: 0.75, alpha: 0.5, colorSpace: space)!
        let input = CIImage(color: inputColor).cropped(to: bounds)
        for chain in [[paint], [identity, paint]] {
            let effects = try chain.map { try XCTUnwrap(LayerEffect($0, bindings: Bindings([:]), resources: resources)) }
            let passes = LayerEffect.coalesce(effects)
            XCTAssertEqual(passes.count, 1, file: file, line: line)
            let result = try XCTUnwrap(passes.first).apply(to: input, time: 0, canvas: input)
            for (index, pixel) in expected.enumerated() {
                var actual = [UInt8](repeating: 0, count: 4)
                context.render(result, toBitmap: &actual, rowBytes: 4,
                               bounds: CGRect(x: 8 + 16 * index, y: 8, width: 1, height: 1),
                               format: .RGBA8, colorSpace: space)
                for c in actual.indices {
                    XCTAssertEqual(Int(actual[c]), pixel[c], accuracy: 2,
                                   "\(name) chain \(chain.count), stripe \(index), RGBA \(actual)", file: file, line: line)
                }
            }
        }
    }

    func testOpacityMultipliesPremultipliedCoverageInStandaloneAndFusedPasses() throws {
        try check("opacity", expected: [[0, 0, 0, 0], [8, 16, 48, 64], [16, 32, 96, 128]])
        try check("opacity", alpha: 0.5, expected: [[0, 0, 0, 0], [4, 8, 24, 32], [8, 16, 48, 64]])
    }

    func testTintUsesSourceValueThenInterpolatesByMaskedStrengthInBothPaths() throws {
        try check("tint", alpha: 0.5, expected: [[16, 32, 96, 128], [36, 24, 72, 128], [56, 16, 48, 128]])
        try check("tint", mode: 30, expected: [[16, 32, 96, 128], [56, 16, 48, 128], [96, 0, 0, 128]])
        try check("tint", mode: 0, expected: [[16, 32, 96, 128], [72, 16, 48, 128], [128, 0, 0, 128]])
        try check("tint", mode: 2, expected: [[16, 32, 96, 128], [16, 16, 48, 128], [16, 0, 0, 128]])
        try check("tint", mode: 7, expected: [[16, 32, 96, 128], [72, 32, 96, 128], [128, 32, 96, 128]])
    }
}
