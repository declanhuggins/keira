// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class FragmentTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let size = CGSize(width: 16, height: 8)
    private var image: CIImage { CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size)) }

    private func renderer() throws -> FragmentPass {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        return try FragmentPass()
    }

    private func sample(_ image: CIImage, at x: Int = 0, y: Int = 0) -> [Float] {
        var pixel = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBAf, colorSpace: nil)
        return pixel
    }

    private func check(_ pixel: [Float], _ expected: [Float], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(pixel.count, expected.count, file: file, line: line)
        for (actual, wanted) in zip(pixel, expected) {
            XCTAssertEqual(actual, wanted, accuracy: 0.002, file: file, line: line)
        }
    }

    func testNumericVariantsRemoveInactiveSamplersAndClock() throws {
        let source = """
        // [COMBO] {"combo":"MODE","default":2}
        uniform sampler2D g_Texture1; // {"combo":"MASK"}
        #define CHOICE 2
        void main() {
        #if MODE == 0
          gl_FragColor = vec4(g_Time);
        #elif MODE >= CHOICE && (!MASK || defined(DISABLE))
          #ifdef CHOICE
          gl_FragColor = texture2D(g_Texture0, v_TexCoord);
          #endif
        #else
          gl_FragColor = texture2D(g_Texture1, v_TexCoord);
        #endif
        }
        """
        let normal = try FragmentPlan(source, parameters: [:], bindings: Bindings([:]))
        XCTAssertEqual(normal.requiredTextures, [0])
        XCTAssertTrue(normal.isStatic)
        let mask = try FragmentPlan(source, parameters: [:], bindings: Bindings([:]), boundTextures: [0, 1])
        XCTAssertEqual(mask.requiredTextures, [1])
        let timed = try FragmentPlan(source, parameters: [:], bindings: Bindings(["mode": "0"]),
                                     combos: ["MODE": ["value": 2, "user": "mode"]])
        XCTAssertTrue(timed.requiredTextures.isEmpty)
        XCTAssertFalse(timed.isStatic)
    }

    func testStrictCombinationAndParserLimits() throws {
        let valid = "void main(){gl_FragColor=vec4(1.0);}"
        let invalid = [
            "#if UNKNOWN\n" + valid + "\n#endif",
            "#if 1\n" + valid,
            "#if 0\n#include \"arbitrary\"\n#endif\n" + valid,
            "#if 1\n#else\n#else\n#endif\n" + valid,
            "#if 1\n#else\n#elif 0\n#endif\n" + valid,
            "#define UNKNOWN(x) x\n" + valid,
            "#define BAD 1.0e80\n" + valid,
            "#if 1 || mystery()\n" + valid + "\n#endif",
            String(repeating: "#if 1\n", count: 9) + valid + String(repeating: "\n#endif", count: 9),
            String(repeating: "#if 0\n#endif\n", count: 65) + valid,
            "/* unfinished\n" + valid,
            "void main(){vec2 a = vec2(1); a.xx = vec2(0); gl_FragColor=vec4(a,1,1);}",
            "void main(){gl_FragColor = vec4(cross(vec2(1), vec2(0)), 1, 1);}",
            "uniform float a; // {\"default\":{\"script\":\"ignore\"}}\n" + valid,
        ]
        for source in invalid {
            XCTAssertThrowsError(try FragmentPlan(source, parameters: [:], bindings: Bindings([:])),
                                 String(source.prefix(48)))
        }
        for value: Any in [1.5, -1_000_000, "1 || 0", ["value": 1, "script": "unknown"]] {
            XCTAssertThrowsError(try FragmentPlan(valid, parameters: [:], bindings: Bindings([:]),
                                                  combos: ["MODE": value]))
        }
    }

    func testTypedFragmentImportsResolveDimensionsAndMathOnMetal() throws {
        let source = """
        #include "common.h"
        #include "common_fragment.h"
        varying highp vec2 v_TexCoord;
        void main() {
            float phase = frac(g_Time * M_1_PI);
            float height = g_Texture0Resolution.y / g_Screen.x;
            gl_FragColor = vec4(phase, height, g_TexelSizeHalf.x * g_Screen.x,
                                texSample2D(g_Texture0, v_TexCoord).a);
        }
        """
        let plan = try FragmentPlan(source, parameters: [:], bindings: Bindings([:]))
        XCTAssertEqual(plan.requiredTextures, [0])
        XCTAssertFalse(plan.isStatic)
        let result = try renderer().apply(plan, time: .pi / 4, input: image, sources: [:],
                                          screenSize: CGSize(width: 32, height: 16))
        check(sample(result), [0.25, 0.25, 0.5, 1])
    }

    func testTypedCastsBroadcastAndTruncateOnlyWithLibraryImport() throws {
        let source = """
        #include "common.h"
        void main() {
            vec2 low = CAST2(vec3(0.125, 0.25, 0.75));
            gl_FragColor = vec4(low, CAST2(0.5));
        }
        """
        let plan = try FragmentPlan(source, parameters: [:], bindings: Bindings([:]))
        let result = try renderer().apply(plan, time: 0, input: image, sources: [:])
        check(sample(result), [0.0625, 0.125, 0.25, 0.5]) // Premultiplied output.
        let variant = source.replacingOccurrences(of: "common.h", with: "common_fragment.h")
        XCTAssertNoThrow(try FragmentPlan(variant, parameters: [:], bindings: Bindings([:])))
        for rejected in [
            "void main() { gl_FragColor = CAST4(1.0); }",
            "#include \"common.h\"\nvoid main() { gl_FragColor = CAST4(vec2(1.0)); }",
            "#include \"common.h\"\nvoid main() { gl_FragColor = CAST4(1.0, 0.5); }"
        ] {
            XCTAssertThrowsError(try FragmentPlan(rejected, parameters: [:], bindings: Bindings([:])))
        }
    }

    func testFragmentImportsCannotResolveFilesMacrosOrUnknownCode() throws {
        let main = "void main(){ gl_FragColor=vec4(saturate(1)); }"
        let known = "#include \"common.h\"\n"
        for source in [
            "#include \"../common.h\"\n" + main, "#include \"other.h\"\n" + main,
            "#include <common.h>\n" + main, "#include \"common.h\" unexpected\n" + main,
            "#if 0\n" + known + "#endif\n" + main, known + known + main,
            "uniform float x;\n" + known + main, known + "void main(){ gl_FragColor=vec4(1); }",
            known + "void main(){gl_FragColor=vec4(unknown(M_PI));}",
            known + "void main(){gl_FragColor=vec4(M_PI, g_TexelSize, 1);}",
            "#include \"common_fragment.h\"\nvoid main(){gl_FragColor=g_Texture8Resolution;}"
        ] {
            XCTAssertThrowsError(try FragmentPlan(source, parameters: [:], bindings: Bindings([:])))
        }
    }

    func testUnusedVariantUniformNeedsNoValueAndCaseFoldedBindingsAreUnambiguous() throws {
        let source = """
        uniform highp float g_Qty; // {"material":"Amount"}
        uniform float g_Offset;
        uniform float unused;
        void main() {
        #if EXTRA
            gl_FragColor=vec4(vec3(unused),1);
        #else
            gl_FragColor=vec4(g_Qty,g_Offset,0,1);
        #endif
        }
        """
        var parameters: Object = ["AMOUNT": 0.25, "Offset": 0.75]
        let plan = try FragmentPlan(source, parameters: parameters, bindings: Bindings([:]), combos: ["EXTRA": 0])
        let result = try renderer().apply(plan, time: 0, input: image, sources: [:])
        check(sample(result), [0.25, 0.75, 0, 1])
        XCTAssertThrowsError(try FragmentPlan(source, parameters: parameters, bindings: Bindings([:]), combos: ["EXTRA": 1]))
        parameters["amount"] = 1
        XCTAssertThrowsError(try FragmentPlan(source, parameters: parameters, bindings: Bindings([:]), combos: ["EXTRA": 0]))
        let varying = "varying vec3 vertexNormal; void main(){gl_FragColor=vec4(vertexNormal,1);}"
        XCTAssertThrowsError(try FragmentPlan(varying, parameters: ["vertexnormal": "1 0 0"], bindings: Bindings([:])))
    }

    func testUniformArraysUseBoundedLiteralIndicesAndNumericConditions() throws {
        let source = """
        #define COUNT 2
        uniform highp vec3 g_Colors[COUNT];
        void main() {
        #if (MODE) == (COUNT)
            gl_FragColor = vec4(mix(g_Colors[0],g_Colors[1],0.25),1);
        #else
            gl_FragColor = vec4(0);
        #endif
        }
        """
        let parameters: Object = ["Colors": [[1, 0, 0], [0, 1, 0]]]
        let plan = try FragmentPlan(source, parameters: parameters, bindings: Bindings([:]), combos: ["MODE": 2])
        let output = try renderer().apply(plan, time: 0, input: image, sources: [:])
        check(sample(output), [0.75, 0.25, 0, 1])
        XCTAssertThrowsError(try FragmentPlan(source, parameters: [:], bindings: Bindings([:]), combos: ["MODE": 2]))
        for index in ["2", "-1", "g_Time", "0+0", ""] {
            let candidate = source.replacingOccurrences(of: "g_Colors[0]", with: "g_Colors[\(index)]")
            XCTAssertThrowsError(try FragmentPlan(candidate, parameters: parameters, bindings: Bindings([:]),
                                                  combos: ["MODE": 2]))
        }
        let inactive = try FragmentPlan(source, parameters: [:], bindings: Bindings([:]), combos: ["MODE": 0])
        XCTAssertTrue(inactive.isStatic)
        for declaration in ["uniform float a[17];", "uniform vec2 b[0];", "uniform sampler2D g_Texture1[2];",
                            "varying vec2 v_TexCoord[4];"] {
            XCTAssertThrowsError(try FragmentPlan(declaration + "void main(){gl_FragColor=vec4(1);}",
                                                  parameters: [:], bindings: Bindings([:])))
        }
    }

    func testVertexDependentInputsCannotBeSynthesizedFromUniformsOrUVs() throws {
        for (type, name, expression) in [
            ("vec3", "viewDirection", "vec4(viewDirection,1)"),
            ("vec3", "surfaceColor", "vec4(surfaceColor,1)"),
            ("vec4", "surfaceNormal", "surfaceNormal"),
            ("vec4", "v_TexCoord", "vec4(v_TexCoord.zw,0,1)"),
            ("vec4", "v_TexCoord0", "texture2D(g_Texture0,v_TexCoord0)")
        ] {
            let source = "varying \(type) \(name); void main(){gl_FragColor=\(expression);}"
            XCTAssertThrowsError(try FragmentPlan(source, parameters: [name: "1 1 1 1"], bindings: Bindings([:]))) {
                guard case SceneDrawingError.unsupported(let detail) = $0 else { return XCTFail("\($0)") }
                XCTAssertTrue(detail.hasPrefix("fragment vertex"))
            }
        }
        let source = "varying vec4 v_TexCoord; void main(){gl_FragColor=vec4(v_TexCoord.xy,0,1);}"
        let plan = try FragmentPlan(source, parameters: [:], bindings: Bindings([:]))
        let result = try renderer().apply(plan, time: 0, input: image, sources: [:])
        check(sample(result, at: 2, y: 3), [2.5 / 16, 3.5 / 8, 0, 1])
    }

    func testPixelCoordinatesUniformDefaultsAndMaterialAlias() throws {
        let source = """
        uniform vec3 g_Screen;
        uniform vec4 g_Texture1Resolution;
        uniform vec2 g_TexelSize;
        uniform vec2 g_TexelSizeHalf;
        uniform float g_Level; // {"default":0.25,"material":"gain"}
        void main() {
            vec2 uv = gl_FragCoord.xy * (2.0 * g_TexelSizeHalf);
            uv.y += g_TexelSize.y;
            float ratio = (g_Texture1Resolution.x / g_Texture1Resolution.w) / g_Screen.z;
            gl_FragColor = vec4(uv, ratio * g_Level, 1.0);
        }
        """
        let engine = try renderer()
        let texture = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        for (settings, expected): (Object, Float) in [([:], 0.125), (["gain": 0.75], 0.375)] {
            let plan = try FragmentPlan(source, parameters: settings, bindings: Bindings([:]))
            let output = try engine.apply(plan, time: 0, input: image, sources: [1: texture],
                                          screenSize: CGSize(width: 32, height: 16))
            check(sample(output, at: 3, y: 1), [3.5 / 32, 2.5 / 16, expected, 1])
        }
        let plain = try FragmentPlan("void main(){gl_FragColor=vec4(1);}", parameters: [:], bindings: Bindings([:]))
        XCTAssertThrowsError(try engine.apply(plain, time: 0, input: CIImage(color: .white), sources: [:]))
    }

    func testGeometryMathAndVectorWritesOnMetal() throws {
        let engine = try renderer()
        func run(_ statements: String) throws -> [Float] {
            let plan = try FragmentPlan("void main(){\(statements)}", parameters: [:], bindings: Bindings([:]))
            return sample(try engine.apply(plan, time: 0, input: image, sources: [:]))
        }
        check(try run("""
            vec2 p = normalize(vec2(3.0,4.0));
            p.yx = p.xy;
            vec3 axis = cross(vec3(1,0,0),vec3(0,1,0));
            vec3 r = reflect(vec3(0,0,-1),axis);
            gl_FragColor=vec4(p, distance(r,vec3(0,0,0)),1);
            """), [0.8, 0.6, 1, 1])
        check(try run("""
            const float PI = radians(180);
            gl_FragColor=vec4(atan(1,1)/PI, degrees(acos(0))/180, asin(1)/PI, 1);
            """), [0.25, 0.5, 0.5, 1])
        check(try run("""
            gl_FragColor=vec4(mod(-1.25,1.0), abs(fmod(-1.25,1.0)), step(0.2,0.2), 1);
            """), [0.75, 0.25, 1, 1])
        check(try run("""
            vec3 c=vec3(sqrt(0.25), inversesqrt(16.0), log2(exp2(0.75)));
            c.g *= saturate(2.0);
            gl_FragColor=vec4(c,1);
            """), [0.5, 0.25, 0.75, 1])
        let clock = try FragmentPlan("uniform float g_Time; void main(){ gl_FragColor = vec4(vec3(g_Time),1); }",
                                     parameters: [:], bindings: Bindings([:]))
        let rolled = try engine.apply(clock, time: 432_000.25, input: image, sources: [:])
        check(sample(rolled), [0.25, 0.25, 0.25, 1])
    }

    func testFixedLinksGenerateChangingOpaquePixelsAtBoundedResolution() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        let renderer = try ImageMotionPass()
        let motion = try ImageMotion(.links, settings: [:], bindings: Bindings([:]), base: nil)
        let area = CGRect(x: 0, y: 0, width: 768, height: 384)
        func pixels(_ time: Double) throws -> [Float] {
            let frame = try renderer.apply(motion, time: time, input: CIImage(color: .clear).cropped(to: area),
                                           sources: [:])
            XCTAssertEqual(frame.extent, area)
            return (0..<16).map {
                let pixel = sample(frame, at: 310 + 10 * $0, y: 180)
                XCTAssertEqual(pixel[3], 1, accuracy: 0.001)
                return pixel[0]
            }
        }
        let start = try pixels(0)
        XCTAssertTrue(start.contains { $0 > 0.2 })
        XCTAssertNotEqual(start, try pixels(1))
    }

    func testCustomEffectCombosOverrideMaterialAndUpdateAtomically() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal pixel check") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["shaders", "effects/variant"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        func write(_ name: String, _ object: Object) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: root.appendingPathComponent(name))
        }
        try context.writePNGRepresentation(of: image, to: root.appendingPathComponent("white.png"),
                                           format: .RGBA8, colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        try """
        // [COMBO] {"combo":"TINT","default":0}
        void main() {
            vec4 c = texSample2D(g_Texture0, v_TexCoord);
        #if TINT == 1
            c.rgb *= vec3(1,0,0);
        #elif TINT == 2
            c.rgb *= vec3(0,1,0);
        #else
            c.rgb *= vec3(0,0,1);
        #endif
            gl_FragColor = c;
        }
        """.write(to: root.appendingPathComponent("shaders/variant.frag"), atomically: true, encoding: .utf8)
        try write("material.json", ["passes": [["shader": "variant", "combos": ["TINT": 1]]]])
        let dependencies = ["material.json", "shaders/variant.frag"]
        func definition(_ files: [String]) throws {
            try write("effects/variant/effect.json", ["passes": [["material": "material.json"]],
                                                      "dependencies": files])
        }
        try definition(dependencies)
        let pass: Object = ["combos": ["TINT": ["value": 2, "user": "choice"]]]
        let effect: Object = ["file": "effects/variant/effect.json", "passes": [pass]]
        try write("scene.json", ["objects": [["image": "white.png", "effects": [effect]]]])
        let archive = try SceneArchive(manifestURL: root.appendingPathComponent("scene.json"))
        let scene = try SceneComposition(archive: archive)
        check(sample(try scene.frame(at: 0, size: size, pointer: nil)), [0, 1, 0, 1])
        try scene.update(properties: ["choice": "1"])
        check(sample(try scene.frame(at: 0, size: size, pointer: nil)), [1, 0, 0, 1])
        XCTAssertThrowsError(try scene.update(properties: ["choice": "1; unauthorized()"]))
        check(sample(try scene.frame(at: 0, size: size, pointer: nil)), [1, 0, 0, 1])
        for extra in ["../material.json", "shaders/variant.vert", "white.png", "https://example.com/file"] {
            try definition(dependencies + [extra])
            XCTAssertThrowsError(try SceneComposition(archive: SceneArchive(manifestURL: root.appendingPathComponent("scene.json"))))
        }
    }
}
