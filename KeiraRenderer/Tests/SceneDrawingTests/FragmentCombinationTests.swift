// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class FragmentCombinationTests: XCTestCase {
    private let program = """
    void main() {
    #if SHOW_CLOCK
        gl_FragColor = vec4(g_Time);
    #else
        gl_FragColor = vec4(1.0);
    #endif
    }
    """

    func testBlendingLibraryUsesOnlyTypedConstantModes() throws {
        let bindings = try Bindings([:])
        func plan(_ mode: String, imported: Bool = true, top: String = "vec3(0,1,0)") throws -> FragmentPlan {
            let header = imported ? "#include \"common_blending.h\"\n" : ""
            let sample = "ApplyBlending(\(mode),vec3(1,0,0),\(top),0.25)"
            return try FragmentPlan(header + "void main(){gl_FragColor=vec4(\(sample),1);}",
                                    parameters: [:], bindings: bindings, combos: ["MODE": 7])
        }
        for invalid in ["-1", "33", "1+1", "MODE+1", "g_Time", "unknown", "1.5"] {
            XCTAssertThrowsError(try plan(invalid))
        }
        XCTAssertThrowsError(try plan("MODE", imported: false))
        XCTAssertThrowsError(try plan("MODE", top: "vec4(1)"))
        let bad = "#include \"common_blending.h\"\nvoid main(){gl_FragColor=vec4(unknown(1));}"
        XCTAssertThrowsError(try FragmentPlan(bad, parameters: [:], bindings: bindings))
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        let renderer = try FragmentPass()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let image = CIImage(color: .white).cropped(to: bounds)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        for (mode, expected) in [("MODE", [1, 0.25, 0, 1]), ("0", [0.75, 0.25, 0, 1]), ("2", [0.75, 0, 0, 1])] {
            let output = try renderer.apply(plan(mode), time: 0, input: image, sources: [:])
            var pixel = [Float](repeating: 0, count: 4)
            context.render(output, toBitmap: &pixel, rowBytes: 16, bounds: bounds, format: .RGBAf, colorSpace: nil)
            for index in pixel.indices { XCTAssertEqual(Double(pixel[index]), expected[index], accuracy: 0.002) }
        }
    }

    func testOmittedFlagRequiresAnExplicitSiblingForTheSameFragment() throws {
        let bindings = try Bindings([:])
        for order in [[false, true], [true, false]] {
            let group = FragmentCombinations()
            let flags = try group.flags(for: "test.frag")
            for enabled in order {
                let plan = try FragmentPlan(program, parameters: [:], bindings: bindings,
                                            combos: enabled ? ["SHOW_CLOCK": 1] : [:], siblings: flags)
                XCTAssertEqual(plan.isStatic, !enabled)
            }
            try group.validate()
        }

        let group = FragmentCombinations()
        let first = try group.flags(for: "first.frag")
        _ = try FragmentPlan(program, parameters: [:], bindings: bindings, siblings: first)
        _ = try FragmentPlan(program, parameters: [:], bindings: bindings, combos: ["SHOW_CLOCK": 1],
                             siblings: group.flags(for: "other.frag"))
        XCTAssertThrowsError(try group.validate())
        XCTAssertThrowsError(try FragmentPlan(program, parameters: [:], bindings: bindings))
        for condition in ["SHOW_CLOCK == 1", "UNKNOWN || 1", "missing()", "lowercase"] {
            let invalid = program.replacingOccurrences(of: "SHOW_CLOCK", with: condition)
            XCTAssertThrowsError(try FragmentPlan(invalid, parameters: [:], bindings: bindings, siblings: first))
        }
    }

    func testUnverifiedFlagsCannotLeaveGraphConstruction() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("shaders"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, _ data: Object) throws {
            try JSONSerialization.data(withJSONObject: data).write(to: root.appendingPathComponent(path))
        }
        try program.write(to: root.appendingPathComponent("shaders/clock.frag"), atomically: true, encoding: .utf8)
        try write("off.json", ["passes": [["shader": "clock"]]])
        try write("on.json", ["passes": [["shader": "clock", "combos": ["SHOW_CLOCK": 1]]]])
        func scene(_ paths: [String]) throws -> SceneComposition {
            try write("scene.json", ["objects": paths.map { ["image": $0] }])
            let archive = try SceneArchive(manifestURL: root.appendingPathComponent("scene.json"))
            return try SceneComposition(archive: archive)
        }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        XCTAssertThrowsError(try scene(["off.json"]))
        XCTAssertFalse(try scene(["off.json", "on.json"]).isStatic)
        XCTAssertThrowsError(try scene(["off.json"]))
    }
}
