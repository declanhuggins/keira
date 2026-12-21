// SPDX-License-Identifier: MIT

import CoreGraphics
import XCTest
@testable import SceneDrawing

final class SceneScriptLanguageTests: XCTestCase {
    private let size = CGSize(width: 120, height: 80)

    private func attach(_ source: String, to bindings: Bindings, width: Int = 3) throws -> Track {
        let object: Object = ["scale": ["value": 1, "script": source]]
        return try bindings.track(object, "scale", .zero, count: width)
    }

    private func render(_ source: String, width: Int = 3, spectrum: [Float] = []) throws -> Vector {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let track = try attach(source, to: bindings, width: width)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil, spectrum: spectrum)
        return track.at(0)
    }

    func testVectorModuleUsesDegreesAndHandlesZeroDirection() throws {
        let direction = try render("""
            import * as V from 'WEVector';
            export function update(value) {
                let down = V.angleVector2(630);
                return new Vec3(down.y, V.vectorAngle2(down), V.vectorAngle2(new Vec2(0, 0)));
            }
            """)
        XCTAssertEqual(direction.x, -1, accuracy: 1e-10)
        XCTAssertEqual(direction.y, -90, accuracy: 1e-10)
        XCTAssertEqual(direction.z, 0)
        XCTAssertEqual(try render("""
            import * as V from "WEVector";
            export function update(value) { return V.vectorAngle2(new Vec2(-2, 2)); }
            """, width: 1).x, 135, accuracy: 1e-10)
        XCTAssertThrowsError(try render("""
            import * as V from 'WEVector';
            export function update(value) { return V.vectorAngle2(new Vec3(1)); }
            """, width: 1))
    }

    func testLiteralReplacementAndExportedFormattingHelper() throws {
        let bindings = try Bindings(["nickname": "Jo"], sceneScriptEnabled: true,
                                    clock: SceneWallClock(zone: try XCTUnwrap(TimeZone(secondsFromGMT: 0))))
        let text = try bindings.textTrack(["value": "Clock", "script": """
            export function update() {
                const now = new Date();
                const clock = pad(now.getHours()) + ":" + pad(now.getMinutes());
                thisLayer.text = (clock + " $ $").replace("$", engine.userProperties.nickname);
            }
            export function pad(n) {
                if (n < 10) { n = "0" + n; }
                return n;
            }
            """])
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil, date: Date(timeIntervalSince1970: 420))
        XCTAssertEqual(text.value, "00:07 Jo $")
        XCTAssertEqual(try ScriptValue.replace("abc", [.text("b"), .text("$$$&$'$\u{60}")]), .text("a$bcac"))
        XCTAssertEqual(try ScriptValue.replace("abc", [.text("x"), .undefined]), .text("abc"))
        XCTAssertEqual(try ScriptValue.replace("abc", [.text(""), .text("😀")]), .text("😀abc"))
        XCTAssertThrowsError(try ScriptValue.replace(String(repeating: "x", count: 4096), [.text("x"), .text("$'")]))
        for helper in ["cursorDown", "mediaPlaybackChanged", "keyDown"] {
            XCTAssertThrowsError(try SceneScriptProgram("""
                export function \(helper)(x) { return x; }
                export function update(x) { return \(helper)(x); }
                """))
        }
        XCTAssertThrowsError(try SceneScriptProgram("export function unused() {} export function update(v) {return v;}"))
    }

    func testOnlyBuiltInModulesCanBeImported() throws {
        let result = try render("""
            import * as Numbers from 'WEMath';
            export function update(value) {
                return new Vec3(Numbers.deg2rad * Numbers.rad2deg, Numbers.smoothStep(2, 0, 1), Numbers.mix(2, 6, 2));
            }
            """)
        XCTAssertEqual(result.x, 1, accuracy: 1e-10)
        XCTAssertEqual(result.y, 0.5)
        XCTAssertEqual(result.z, 10)
        let color = try render("""
            import * as C from "WEColor";
            export function update(value) {
                let hsv = C.rgb2hsv(C.normalizeColor(new Vec3(30, 120, 15)));
                hsv.x -= 1;
                return C.expandColor(C.hsv2rgb(hsv));
            }
            """)
        for (lane, expected) in [30.0, 120, 15].enumerated() {
            XCTAssertEqual(color[lane], expected, accuracy: 1e-9)
        }
        for module in ["./WEMath", "Other", "https://example.invalid/module", "WEColor.js"] {
            XCTAssertThrowsError(try SceneScriptProgram("""
                import * as Numbers from '\(module)';
                export function update(value) { return value; }
                """))
        }
    }

    func testConditionalStoresSelectOneBranchAndReturnTheAssignedValue() throws {
        let source = """
            let enabled = true;
            export function update(value) {
                enabled ? value = 7 : value = 1 / 0;
                return value = value + 2;
            }
            """
        XCTAssertEqual(try render(source, width: 1).x, 9)
        XCTAssertThrowsError(try render("export function update(v) { return thisLayer.origin = 4; }"))
        XCTAssertThrowsError(try render("export function update(v) { const fixed = 1; return fixed = 2; }"))
    }

    func testStringIndexAndLiteralArrayIterationStayBounded() throws {
        let result = try render("""
            let names = ["Sun", "Mon", "Tue"];
            export function update(value) {
                let total = 0;
                names.forEach((label, index) => {
                    if (typeof label === 'string' || label instanceof String) {
                        total += label.length + index;
                    }
                });
                return new Vec3(total, names[1][0] == 'M', typeof names[0][3] === 'undefined');
            }
            """)
        XCTAssertEqual(result.x, 12)
        XCTAssertEqual(result.y, 1)
        XCTAssertEqual(result.z, 1)
        XCTAssertThrowsError(try render("""
            const list = [\(Array(repeating: "'a'", count: 32).joined(separator: ","))];
            export function update(v) {
                list.forEach((x) => { list.forEach((y) => { list.forEach((z) => { v = 1; }); }); });
                return v;
            }
            """))
        XCTAssertThrowsError(try SceneScriptProgram("export function update(v) { v.forEach(eval); }"))
    }

    func testForwardReferencesHaveLexicalParametersAndCanUpdateGlobals() throws {
        let source = """
            const gain = 2;
            let runs = 0;
            export function init() { resize(engine.screenResolution); }
            export function resizeScreen(bounds) {
                const gain = 99;
                resize(bounds);
            }
            function resize(dims) {
                runs++;
                thisLayer.scale = new Vec3(unit(dims.x, 60), unit(dims.y, 40), runs);
            }
            function unit(length, divisor) { return gain * length / divisor; }
            """
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let scale = try attach(source, to: bindings)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(scale.at(0), Vector(4, 4, 1, 0))
        try bindings.beginFrame(time: 1, canvas: size, size: CGSize(width: 180, height: 160), pointer: nil)
        XCTAssertEqual(scale.at(1), Vector(6, 8, 2, 0))
        XCTAssertThrowsError(try render("""
            function leak() { return privateLocal; }
            export function update() { const privateLocal = 1; return leak(); }
            """))
    }

    func testAscendingAndDescendingLoopsReadAudioAndPropagateEarlyReturn() throws {
        let source = """
            const signal = engine.registerAudioBuffers(engine.AUDIO_RESOLUTION_64);
            function average(bands) {
                let result = 0;
                for (let i = 0; i < bands.length; i++) {
                    const value = bands[i];
                    result += value;
                }
                return result / bands.length;
            }
            function highest(bands) {
                for (var i = bands.length - 1; i >= 0; --i) {
                    if (bands[i] > 0) { return i; }
                }
                return -1;
            }
            export function update() {
                return new Vec3(average(signal.left), highest(signal.right), average(signal.average));
            }
            """
        var spectrum = [Float](repeating: 0, count: 128)
        spectrum[3] = 1
        spectrum[63] = 0.5
        spectrum[65] = 0.5
        spectrum[118] = 1
        XCTAssertEqual(try render(source, spectrum: spectrum), Vector(1.5 / 64, 54, 1.5 / 64, 0))
        XCTAssertEqual(try render(source), Vector(0, -1, 0, 0))
    }

    func testCallGraphRejectsUnknownDynamicRecursiveAndExcessivelyDeepFunctions() throws {
        for source in [
            "function a(v) { return b(v); } function b(v) { return a(v); }",
            "function a() { return a(); }",
            "function a(v) { return neverDefined(v); }",
            "function a(v) { return v.doSomething(); }",
            "function a(v) { return v['copy'](); }",
            "function a(v) {} function a() {}",
            "function a(v,v) {}",
            "function a(v) {} function b() { a(1, 2); }",
            "function eval(value) { return value; }",
            "function b() { return fetch('x'); }"
        ] {
            XCTAssertThrowsError(try SceneScriptProgram(source + " export function update(p) { return p; }"), source)
        }
        let helpers = (1...8).map { "function f\($0)() {return f\($0 + 1)();}" }.joined()
        XCTAssertThrowsError(try SceneScriptProgram(
            helpers + " function f9() {return 1;} export function update() {return f1();}"
        ))
    }

    func testCountedLoopsEnforceLocalAndFrameBudgetsWithoutCommittingPartialOutput() throws {
        let loop = "for (let n=0; n<128; n+=1) { total++; }"
        let source = "export function update() { let total=0; " + loop + " return total; }"
        XCTAssertEqual(try render(source).x, 128)
        XCTAssertThrowsError(try render(source.replacingOccurrences(of: "n<128", with: "n<129")))
        XCTAssertThrowsError(try render(source.replacingOccurrences(of: "total++", with: "n=0")))
        for unsupported in ["for (;;) {}", "for (let n=0; n<1; n--) {}", "while (true) {}"] {
            XCTAssertThrowsError(try SceneScriptProgram(source.replacingOccurrences(of: loop, with: unsupported)))
        }
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let first = try attach("export function update(v) { return v.multiply(2); }", to: bindings)
        _ = try attach(source.replacingOccurrences(of: "total++", with: loop), to: bindings)
        XCTAssertThrowsError(try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)) { error in
            guard case SceneDrawingError.budget("SceneScript execution") = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(first.at(0), Vector(1, 1, 1, 0))
    }

    func testNestedExpressionsAndHelpersShareAStackLimit() throws {
        let chain = String(repeating: ".copy()", count: 20)
        let source = """
            function a(p) { return p; }
            function b(p) { return a(p)\(chain); }
            function c(p) { return b(p)\(chain); }
            export function update(v) { return c(v)\(chain); }
            """
        XCTAssertThrowsError(try render(source)) { error in
            guard case SceneDrawingError.budget("SceneScript stack") = error else { return XCTFail("\(error)") }
        }
    }

    func testVectorGeometryUsesDegreesAndRetainsUnaffectedDimensions() throws {
        let result = try render("""
            export function update() {
                const direction = new Vec2(2, 0).rotate(90);
                const arc = direction.angleBetween(new Vec2(1, 0));
                const origin = new Vec3(5, 5, 8).add(direction.perpendicular());
                const radius = new Vec3(1, 0, 0).cross(new Vec3(0, 1, 0)).length();
                return new Vec3(arc, origin.x, origin.z * radius);
            }
            """)
        XCTAssertEqual(result.x, -90, accuracy: 1e-8)
        XCTAssertEqual(result.y, 7, accuracy: 1e-8)
        XCTAssertEqual(result.z, 8, accuracy: 1e-8)
        let spherical = try render("""
            export function update() {
                return Vec3.fromSpherical(3, 75, -48).toSpherical();
            }
            """)
        XCTAssertEqual(spherical.x, 3, accuracy: 1e-8)
        XCTAssertEqual(spherical.y, 75, accuracy: 1e-8)
        XCTAssertEqual(spherical.z, -48, accuracy: 1e-8)
    }

    func testVectorComponentMathAndGeometricOperations() throws {
        XCTAssertEqual(try render("""
            export function update() {
                const v = new Vec4('-1 0.25 -1.25 2');
                const result = v.mod(3).step(2).add(v.fract()).min(1).max(0);
                return new Vec4(result.toString());
            }
            """, width: 4), Vector(1, 0.25, 0.75, 1))
        XCTAssertEqual(try render("""
            export function update() {
                const incident = new Vec3(0, -1, 0);
                const normal = new Vec3(0, 1, 0);
                const reflected = incident.reflect(normal).project(normal);
                const refracted = incident.refract(normal, 0.75);
                const p = new Vec3(-1, 0.5, 2).smoothStep(0,1);
                return new Vec3(p.y, reflected.equals(normal) ? 1 : 0, refracted.distanceSqr(normal));
            }
            """), Vector(0.5, 1, 4, 0))
        XCTAssertThrowsError(try render("export function update(){ return new Vec3('1 nan 0'); }"))
        XCTAssertThrowsError(try render("export function update(v){ return v.mod(0); }"))
    }
}

extension SceneScriptLanguageTests {
    func testDateReadsOneClockSampleAndPreservesAnEarlierTimestamp() throws {
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: -5 * 3600))
        let bindings = try Bindings([:], sceneScriptEnabled: true, clock: SceneWallClock(zone: zone))
        let time = try attach("""
            let start;
            export function init() { start = new Date(); }
            export function update() {
                const now = new Date();
                const integral = now.getHours() * 60 + now.getMinutes();
                const seconds = now.getSeconds() + now.getMilliseconds() / 1000;
                return new Vec3(integral, seconds, Date.now() - start.getTime());
            }
            """, to: bindings)
        let midnight = Date(timeIntervalSince1970: 5 * 3600)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil, date: midnight)
        XCTAssertEqual(time.at(0), .zero)
        try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil,
                                date: midnight.addingTimeInterval(3662.375))
        XCTAssertEqual(time.at(1), Vector(61, 2.375, 3_662_375, 0))
    }

    func testRandomValuesAreLocalToTheBindingAndRepeatAfterRewind() throws {
        let source = """
            export function update() {
                return new Vec3(Math.random(), Math.hypot(3,4), Math.trunc(-1.9));
            }
            """
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let a = try attach(source, to: bindings), b = try attach(source, to: bindings)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        let initial = a.at(0)
        XCTAssertTrue((0..<1.0).contains(initial.x))
        XCTAssertNotEqual(initial.x, b.at(0).x)
        XCTAssertEqual(initial.y, 5)
        XCTAssertEqual(initial.z, -1)
        try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
        XCTAssertNotEqual(initial, a.at(1))
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(initial, a.at(0))
    }
}
