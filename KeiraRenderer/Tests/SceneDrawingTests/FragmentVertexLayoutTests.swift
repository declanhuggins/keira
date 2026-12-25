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

extension FragmentVertexLayoutTests {
    private var scrollingVertex: String {
        """
        #include "common_vertex.h"
        in vec4 a_Position;
        in vec2 a_TexCoord0;
        uniform mat4 g_ModelViewProjectionMatrix;
        uniform float g_Time;
        uniform float g_Rate; // {"material":"velocity","default":0.125}
        out vec4 v_Layers;
        void main() {
            gl_Position = mul(a_Position, g_ModelViewProjectionMatrix);
            v_Layers.xy = a_TexCoord0.yx * vec2(1, 0.5);
            v_Layers.x += g_Time * g_Rate;
            v_Layers.zw = a_TexCoord0 * 0.75;
            v_Layers.z -= g_Time * g_Rate * 0.5;
        }
        """
    }

    private func readFirstPixel(_ result: CIImage) -> [Float] {
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        var pixel = [Float](repeating: 0, count: 4)
        context.render(result, toBitmap: &pixel, rowBytes: 16,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return pixel
    }

    func testLinkedTransformsUseMappedPropertiesAndSharedClock() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        let source = """
            in vec4 v_Layers;
            void main() {
                gl_FragColor.rgb = vec3(v_Layers.x, v_Layers.y, v_Layers.z);
                gl_FragColor.a = 1;
            }
            """
        let settings: Object = ["usershadervalues": ["speed": "VELOCITY", "missing": "gain"],
                                "constantshadervalues": ["Velocity": 0.5, "gain": 0.375]]
        let bindings = try Bindings(["speed": "0.25"])
        let parameters = try MaterialStep.parameters(settings, bindings: bindings)
        XCTAssertEqual(try bindings.scalar(parameters, "gain"), 0.375)
        let plan = try FragmentPlan(source, parameters: parameters, bindings: bindings) {
            try FragmentVertexLayout(Data(self.scrollingVertex.utf8), parameters: parameters, bindings: bindings)
        }
        let renderer = try FragmentPass()
        let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        func evaluate(_ plan: FragmentPlan, _ time: Double) throws -> [Float] {
            readFirstPixel(try renderer.apply(plan, time: time, input: image, sources: [:]))
        }
        XCTAssertFalse(plan.isStatic)
        XCTAssertEqual(try evaluate(plan, 0), [0.5, 0.25, 0.375, 1])
        XCTAssertEqual(try evaluate(plan, 1), [0.75, 0.25, 0.25, 1])
        XCTAssertEqual(try evaluate(plan, 432_001), try evaluate(plan, 1))
        let defaults = try link(source, vertex: scrollingVertex)
        XCTAssertEqual(try evaluate(defaults, 1), [0.625, 0.25, 0.3125, 1])
        let still = try link(source, vertex: scrollingVertex.replacingOccurrences(of: "0.125", with: "0"))
        XCTAssertTrue(still.isStatic)
        XCTAssertThrowsError(try MaterialStep.parameters(["usershadervalues": ["a": "speed", "b": "Speed"]],
                                                         bindings: bindings))
    }

    func testLinkedNormalsUseTextureEncodingAndPerSlotWrapping() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        let source = """
            #include "common_fragment.h"
            in vec4 v_Layers;
            void main() {
                vec3 n = DecompressNormal(texSample2D(g_Texture1, v_Layers.xy + vec2(1,0)));
                gl_FragColor = vec4(n * 0.5 + 0.5, 1);
            }
            """
        let plan = try link(source, vertex: scrollingVertex)
        let renderer = try FragmentPass()
        let rect = CGRect(x: 0, y: 0, width: 1, height: 2)
        let image = CIImage(color: .white).cropped(to: rect)
        let first = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let second = CIImage(color: .white).cropped(to: CGRect(x: 1, y: 0, width: 1, height: 1))
        let normal = first.composited(over: second)
        func evaluate(_ format: Int, _ mask: UInt32) throws -> [Float] {
            // The bottom pixel has editor y = 0.75. The scrolling vertex
            // adds another half at t=4, placing this sample at x=2.25.
            readFirstPixel(try renderer.apply(plan, time: 4, input: image, sources: [1: normal],
                                              repeatMask: mask, normalFormat: format))
        }
        XCTAssertEqual(try evaluate(0, 2), [0.5, 0, 0.5, 1])
        XCTAssertEqual(try evaluate(8, 2), [0, 0.5, 0.5, 1])
        let clamped = try evaluate(0, 1)
        XCTAssertEqual(clamped[0], 1, accuracy: 0.001)
        XCTAssertEqual(clamped[1], 1, accuracy: 0.001)
        let compressed = try evaluate(4, 2)
        XCTAssertEqual(compressed[1], 0.0175, accuracy: 0.001)
        XCTAssertEqual(compressed[2], (1 + sqrt(1 - 0.965 * 0.965)) * 0.5, accuracy: 0.001)
        for bad in ["g_Texture0", "g_Texture2"] {
            XCTAssertThrowsError(try link(source.replacingOccurrences(of: "g_Texture1", with: bad),
                                          vertex: scrollingVertex))
        }
    }

    func testLinkedProgramsRejectUnknownSemanticsAndPartialOutputReads() throws {
        let fragment = "in vec4 v_Layers; void main(){gl_FragColor = v_Layers;}"
        for (a, b) in [
            ("common_vertex.h", "common_fragment.h"),
            ("uniform float g_Time;", ""),
            ("g_Rate * 0.5", "g_Rate * g_Time"),
            ("v_Layers.zw", "v_Layers.yz"),
            ("v_Layers.x +=", "v_Layers.z +="),
            ("vec2(1, 0.5)", "vec2(1, 9999999)"),
            ("in vec4", "#define g_Rate 1\nin vec4")
        ] {
            XCTAssertThrowsError(try link(fragment, vertex: scrollingVertex.replacingOccurrences(of: a, with: b)))
        }
        let prefix = "in vec4 v_Layers; void main() {gl_FragColor.rgb = v_Layers.rgb;"
        for body in ["", "gl_FragColor.a += 1;", "gl_FragColor.a = gl_FragColor.r;",
                     "gl_FragColor.a = 1;" + String(repeating: "gl_FragColor *= 2;", count: 65)] {
            XCTAssertThrowsError(try link(prefix + body + "}", vertex: scrollingVertex))
        }
    }
}

extension FragmentVertexLayoutTests {
    func testPrimaryUVOnlyFragmentUsesAnimatedCompanion() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        let fragment = """
            #include "common_fragment.h"
            varying vec2 v_TexCoord;
            void main() {
                gl_FragColor = vec4(CAST3(v_TexCoord.y), 1);
            }
            """
        let vertex = """
            #include "common_vertex.h"
            uniform mat4 g_ModelViewProjectionMatrix;
            uniform float g_Time;
            uniform float g_Rate; // {"material":"Scroll speed","default":0.5}
            in vec4 a_Position;
            in vec2 a_TexCoord;
            out vec2 v_TexCoord;
            void main() {
                gl_Position = mul(a_Position, g_ModelViewProjectionMatrix);
                v_TexCoord = a_TexCoord * vec2(1, 0.5) + vec2(0, g_Time * g_Rate * 0.5);
            }
            """
        let renderer = try FragmentPass()
        let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let animated = try link(fragment, vertex: vertex)
        XCTAssertFalse(animated.isStatic)
        for (time, expected) in [(0.0, Float(0.25)), (1.0, Float(0.5))] {
            let result = try renderer.apply(animated, time: time, input: image, sources: [:])
            XCTAssertEqual(readFirstPixel(result)[0], expected, accuracy: 0.001)
        }
        let plain = try FragmentPlan(fragment, parameters: [:], bindings: Bindings([:])) { nil }
        XCTAssertTrue(plain.isStatic)
        for replacement in ["g_Time * g_Time", "g_Time + 1", "1", "g_Time * missing"] {
            let invalid = vertex.replacingOccurrences(of: "g_Time * g_Rate * 0.5", with: replacement)
            XCTAssertThrowsError(try link(fragment, vertex: invalid))
        }
    }
}
