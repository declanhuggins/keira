// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class FragmentVertexLayoutTests: XCTestCase {
    private let layout = """
        attribute vec3 a_Position;
        attribute highp vec2 a_TexCoord;
        uniform mat4 g_ModelViewProjectionMatrix;
        varying vec2 v_Coords;
        varying vec4 v_TexCoord;
        void main() {
            gl_Position = g_ModelViewProjectionMatrix * vec4(a_Position, 1.0);
            v_Coords = a_TexCoord.ts;
            v_TexCoord = vec4(a_TexCoord, a_TexCoord.yx);
        }
        """
    private let fragment = """
        varying mediump vec2 v_Coords;
        varying vec4 v_TexCoord;
        void main() {
            gl_FragColor = vec4(v_Coords, v_TexCoord.w, 1);
        }
        """

    private func link(_ source: String, vertex: String) throws -> FragmentPlan {
        try FragmentPlan(source, parameters: [:], bindings: Bindings([:])) {
            try FragmentVertexLayout(Data(vertex.utf8))
        }
    }

    func testCompanionCopiesAndPackedChannelsReachMetal() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shaders = directory.appendingPathComponent("shaders")
        try FileManager.default.createDirectory(at: shaders, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = directory.appendingPathComponent("scene.json")
        try Data("{}".utf8).write(to: manifest)
        try Data(fragment.utf8).write(to: shaders.appendingPathComponent("pair.frag"))
        let resources = SceneResources(try SceneArchive(manifestURL: manifest))
        let pass: Object = ["shader": "pair.frag"]
        XCTAssertThrowsError(try MaterialStep(pass, resources: resources, bindings: Bindings([:])))
        let path = shaders.appendingPathComponent("pair.vert")
        try Data(layout.utf8).write(to: path)
        let step = try MaterialStep(pass, resources: resources, bindings: Bindings([:]))
        let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 4))
        let output = try step.apply(to: image, time: 0, canvas: image)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        for (x, y) in [(0, 0), (1, 3), (6, 2)] {
            var pixel = [Float](repeating: 0, count: 4)
            context.render(output, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBAf, colorSpace: nil)
            let u = (Float(x) + 0.5) / 8, v = (Float(y) + 0.5) / 4
            XCTAssertEqual(pixel, [v, u, u, 1])
        }
        try Data(repeating: 32, count: 32_769).write(to: path)
        XCTAssertThrowsError(try MaterialStep(pass, resources: resources, bindings: Bindings([:])))
    }

    func testTypedUVLayoutIsRequiredForAllLinkedInputs() throws {
        XCTAssertNoThrow(try link(fragment, vertex: layout))
        XCTAssertNoThrow(try link(fragment, vertex: "/* header */\r\n// line\r\n" +
                                    layout.replacingOccurrences(of: "\n", with: "\r\n")))
        let varying = "in vec3 v_Triplet; void main(){gl_FragColor=vec4(v_Triplet,1);}"
        let direct = """
            in vec4 a_Position; in vec2 a_TexCoord0;
            out vec3 v_Triplet; uniform mat4 g_ModelViewProjectionMatrix;
            void main(void) {
                gl_Position = g_ModelViewProjectionMatrix * a_Position;
                v_Triplet = a_TexCoord0.xyx;
            }
            """
        XCTAssertNoThrow(try link(varying, vertex: direct))
        XCTAssertThrowsError(try link(varying, vertex: layout))
        XCTAssertThrowsError(try link(fragment.replacingOccurrences(of: "vec4 v_TexCoord", with: "vec3 v_TexCoord"),
                                      vertex: layout))
        let missing = "varying vec2 v_Coords; void main(){gl_FragColor=vec4(v_Coords,v_TexCoord0);}"
        XCTAssertThrowsError(try link(missing, vertex: layout))
    }

    func testUnknownOrUntrustedVertexSemanticsFailClosed() throws {
        let replacements = [
            ("a_TexCoord.ts", "a_Normal.xy"),
            ("a_TexCoord.ts", "a_TexCoord.zw"),
            ("a_TexCoord.ts", "a_TexCoord.st + vec2(0)"),
            ("a_TexCoord.ts", "a_TexCoord.x"),
            ("a_TexCoord.ts", "a_TexCoord.xy; v_Coords = a_TexCoord.yx"),
            ("a_TexCoord.ts", "a_TexCoord.xy; discard"),
            ("a_TexCoord.ts", "a_TexCoord.xg"),
            ("a_Position, 1.0", "a_Position, 0"),
            ("g_ModelViewProjectionMatrix * ", ""),
            ("gl_Position", "v_Unbound"),
            ("v_Coords = a_TexCoord.ts;", ""),
            ("a_Position;", "a_Position; attribute vec3 a_Normal;"),
            ("void main()", "void main() {} void alternate()"),
        ]
        for (target, replacement) in replacements {
            XCTAssertThrowsError(try link(fragment, vertex: layout.replacingOccurrences(of: target, with: replacement)))
        }
        for invalid in ["#include \"other.h\"\n" + layout, layout + " /* open", layout + "/*/", layout + " extra",
                        layout + String(repeating: "/* open ", count: 1024),
                        String(repeating: "a ", count: 257), String(repeating: " ", count: 32_769)] {
            XCTAssertThrowsError(try link(fragment, vertex: invalid))
        }
    }
}
