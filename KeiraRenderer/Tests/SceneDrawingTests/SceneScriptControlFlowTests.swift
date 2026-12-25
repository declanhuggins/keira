// SPDX-License-Identifier: MIT

import CoreGraphics
import XCTest
@testable import SceneDrawing

final class SceneScriptControlFlowTests: XCTestCase {
    private func label(_ source: String, at time: Double = 0, offset: Int = 0) throws -> String {
        let clock = SceneWallClock(zone: try XCTUnwrap(TimeZone(secondsFromGMT: offset)))
        let bindings = try Bindings([:], sceneScriptEnabled: true, clock: clock)
        let track = try bindings.textTrack(["value": "saved", "script": source])
        try bindings.beginFrame(time: time, canvas: .zero, size: .zero, pointer: nil,
                                date: Date(timeIntervalSince1970: time))
        return track.value
    }

    func testSwitchSelectsOnceUsesStrictEqualityAndFallsThrough() throws {
        let source = """
            let calls = 0;
            function key() { ++calls; return engine.runtime; }
            export function update() {
                let result = "";
                switch (key()) {
                    case "1": return "string";
                    case 0: result += "A";
                    case 1: result += "B"; break;
                    default: result += "C";
                    case 2: result += "D"; break;
                }
                return result + calls;
            }
            """
        XCTAssertEqual(try label(source), "AB1")
        XCTAssertEqual(try label(source, at: 1), "B1")
        XCTAssertEqual(try label(source, at: 2), "D1")
        XCTAssertEqual(try label(source, at: 3), "CD1")
    }

    func testNestedBreakContinueAndReturnTargetTheInnermostConstruct() throws {
        // Test control flow independently of a frame deadline on a busy runner.
        let scripts = SceneScripts(properties: [:], previous: nil)
        let slot = try scripts.bind("""
            function show(n) {
                switch (n) {
                    case 1: return "one";
                    default: return "other";
                }
            }
            export function update() {
                var result = "";
                for (var i = 0; i < 8; i++) {
                    switch (i) {
                        case 0: continue;
                        case 1: result += show(i); break;
                    }
                    if (i > 2) break;
                    result += i;
                }
                return result + "/" + i;
            }
            """, field: "text", base: .zero, width: 1, overrides: [:], text: "saved")
        try scripts.advance(time: 0, canvas: .zero, size: .zero, pointer: nil, spectrum: [],
                            clock: SceneWallClock(), budget: ScriptBudget(duration: .seconds(30)))
        XCTAssertEqual(slot.state.text, "one12/3")
        for source in [
            "break;", "continue;", "switch (1) { default: continue; }",
            "switch (1) { default: break; default: break; }",
            "switch (1) { case engine.runtime: break; }",
            "for (var i=0; i<2; i++) { engine.setTimeout(() => { break; }, 2); }",
            "for (var i=0; i<2; i++) { let a=['x']; a.forEach((s) => { continue; }); }"
        ] {
            XCTAssertThrowsError(try SceneScriptProgram("export function update() { \(source) }"), source)
        }
    }

    func testPaddingLoopsShareTheIterationAndStatementLimits() throws {
        XCTAssertEqual(try label("""
            export function update() {
                let str = "4";
                while (str.length < 3) { str = "0" + str; }
                console.log("pad", str);
                return str;
            }
            """), "004")
        for body in ["", "s += '.';"] {
            XCTAssertThrowsError(try label("""
                export function update() { let s = ''; while (s.length < 129) { \(body) } return s; }
                """)) { error in
                    guard case SceneDrawingError.budget("SceneScript loop iterations") = error else {
                        return XCTFail("\(error)")
                    }
                }
        }
    }

    func testShortWeekdayTableKeepsSavedTextForMissingDays() throws {
        let source = """
            export function update() {
                const labels = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu'];
                return labels[new Date().getDay()];
            }
            """
        // 1 January 1970 was a Thursday in UTC.
        XCTAssertEqual(try label(source), "Thu")
        XCTAssertEqual(try label(source, at: 86_400), "saved")
        XCTAssertEqual(try label(source, at: 2 * 86_400), "saved")
        XCTAssertEqual(try label(source, at: 3 * 86_400), "Sun")
    }

    func testLiteralLabelTableRequiresAllSlotsAndPreservesIndexOrder() throws {
        XCTAssertEqual(try label("""
            export function update() {
                const parts = new Array(3);
                parts[1] = 'mid';
                parts[0] = 'start';
                parts[2] = 'end';
                return parts[new Date().getSeconds()] + parts[0];
            }
            """, at: 2), "endstart")
        for initSource in ["", "a[0] = 'x'; a[0] = 'y';", "a[1] = 'x'; a[2] = 'y';",
                           "a[0] = 'x'; a[1] = engine.runtime;", "a[0] = 'x'; a[1] = 'y'; a[0] = 'z';"] {
            XCTAssertThrowsError(try SceneScriptProgram("""
                export function update() { const a = new Array(2); \(initSource) return a[0]; }
                """))
        }
        XCTAssertThrowsError(try SceneScriptProgram("export function update() { let a = new Array(10000000); }"))
    }

    func testVectorLiteralFeedsColorModuleWithoutExposingObjectProperties() throws {
        XCTAssertEqual(try label("""
            import * as Colors from 'WEColor';
            export function update() {
                const hue = engine.runtime / 3;
                const rgb = Colors.hsv2rgb({x: hue, y: 1, z: 1,});
                return "" + rgb.x + rgb.y + rgb.z;
            }
            """, at: 1), "010")
        for literal in ["{x:1}", "{x:1,y:2,x:3}", "{x:1,y:2,other:4}", "{__proto__:3}"] {
            XCTAssertThrowsError(try SceneScriptProgram("export function update() { return \(literal); }"))
        }
        XCTAssertEqual(try label("""
            export function update() {
                let velocity = new Vec3(-10, 0);
                velocity.multiply(0.5);
                velocity = velocity.reflect(new Vec3(1, 0));
                return velocity.x;
            }
            """), "10")
    }

    func testCalendarCanFillAnotherLayerByName() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let source = """
            export function update() {
                for (let i = 0; i < 2; i++) {
                    thisScene.getLayer(i.toString()).text = i + 1;
                }
                return true;
            }
            """
        _ = try bindings.track(["visible": ["script": source, "value": true]], "visible", .white)
        let captions = [ScriptTextChannel("A"), ScriptTextChannel("B")]
        bindings.setScriptLayers(captions.enumerated().map { index, channel in
            ScriptLayer(name: String(index), parent: nil, origin: nil, scale: Track(.white), angles: Track(.zero),
                        size: .zero, visible: Track(.white), alpha: Track(.white), color: Track(.white),
                        textChannel: channel)
        })
        try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
        XCTAssertEqual(captions.map(\.value), ["1", "2"])
    }

    func testCalendarBoundsUseTheSceneTimeZoneAndCompareInstants() throws {
        let source = """
            export function update() {
                const now = new Date();
                const start = new Date(now.getFullYear(), 0, 1);
                const end = new Date(now.getFullYear(), 0, 2);
                return start <= now && now < end ? (now - start) / 1000 : -1;
            }
            """
        XCTAssertEqual(try label(source, at: 3599, offset: -3600), "-1")
        XCTAssertEqual(try label(source, at: 3600, offset: -3600), "0")
        XCTAssertEqual(try label(source, at: 3601, offset: -3600), "1")
        XCTAssertEqual(try label(source, at: 90000, offset: -3600), "-1")
        XCTAssertEqual(try label("""
            export function update() {
                let date = new Date(2020, 2, 0);
                return date.getDate() + "/" + date.getMonth() + "/" + date.getFullYear();
            }
            """), "29/1/2020")
    }

    func testCountdownAcceptsISOControlsAndUTCRollover() throws {
        XCTAssertEqual(try label("""
            export var scriptProperties = createScriptProperties()
                .addText({name: "date", value: "2024-12-31T21:00:00"})
                .addCheckbox({name: "message", value: "Happy"}).finish();
            export function update() {
                const event = new Date(scriptProperties.date);
                event.setUTCFullYear(new Date().getUTCFullYear());
                return scriptProperties.message + " " + event.getTime() + "/" + event.getUTCHours()
                       + "/" + event.getHours() + "/" + event.getTimezoneOffset();
            }
            """, offset: -4 * 3600), "Happy 3600000/1/21/240")
        XCTAssertEqual(try label("""
            export function update() {
                const date = new Date(-1);
                return date.getUTCMonth() + "/" + date.getUTCDate() + "/" + date.getUTCMilliseconds();
            }
            """), "11/31/999")
        for args in ["1e200", "1e200, 1, 1", "'not a date'", "'2025-13-40T00:00:00'"] {
            XCTAssertThrowsError(try label("export function update() { return new Date(\(args)).getTime(); }"))
        }
    }

    func testTwoPhaseTimeoutRearmsWithoutRecursingOrCapturingPriorCycles() throws {
        let scripts = SceneScripts(properties: [:], previous: nil)
        let clock = SceneWallClock()
        let slot = try scripts.bind("""
            let phase = "on";
            export function init() {
                engine.setTimeout(() => {
                    let next = "on";
                    phase = "off";
                    engine.setTimeout(() => { phase = next; init(); }, 250);
                }, 250);
            }
            export function update() { return phase; }
            """, field: "text", base: .zero, width: 1, overrides: [:], text: "saved")
        func advance(_ time: Double, duration: Duration = .seconds(30)) throws {
            try scripts.advance(time: time, canvas: .zero, size: .zero, pointer: nil,
                                spectrum: [], clock: clock, budget: ScriptBudget(duration: duration))
        }
        // Use scene time for every transition. Inject one missed wall-clock
        // deadline deliberately, independent of test runner scheduling.
        for tick in Array(0...100) + [0, 1] {
            let time = Double(tick) * 0.25
            if tick == 33 {
                try advance(time, duration: .seconds(-1))
                XCTAssertEqual(slot.state.text, "on")
                XCTAssertEqual(slot.state.timers.first?.deadline, time)
            }
            try advance(time)
            XCTAssertEqual(slot.state.text, tick.isMultiple(of: 2) ? "on" : "off", "tick \(tick)")
            XCTAssertEqual(slot.state.timers.count, 1)
            let pending = try XCTUnwrap(slot.state.timers.first)
            XCTAssertEqual(pending.deadline, time + 0.25)
            XCTAssertEqual(pending.captured.reduce(0) { $0 + $1.count }, tick.isMultiple(of: 2) ? 0 : 1)
        }
        for source in [
            "export function init() { init(); }",
            "export function init() { engine.setTimeout(() => { init(); }, 0); }",
            "export function init(x) { engine.setTimeout(() => { init(); }, 5); }",
            "export function init() { engine.setTimeout(() => { engine.setInterval(() => {}, 2); }, 5); }",
            "export function init() { engine.setTimeout(() => { engine.setTimeout(() => { engine.setTimeout(() => {}, 1); }, 1); }, 1); }"
        ] {
            XCTAssertThrowsError(try SceneScriptProgram(source))
        }
    }

    func testPaletteControlsCanSelectAnApprovedMediaColor() throws {
        let source = """
            export var scriptProperties = createScriptProperties()
                .addCheckbox({name: "enabled", value: true}).finish();
            let key = "textColor", color = new Vec3(0);
            export function mediaThumbnailChanged(event) {
                if (scriptProperties.enabled) { color = event[key]; }
            }
            export function update() { return color; }
            """
        func sample(_ source: String) throws -> Vector {
            let bindings = try Bindings([:], sceneScriptEnabled: true)
            let track = try bindings.track(["color": ["value": "0 0 0", "script": source]], "color", .zero, count: 3)
            bindings.overlay?.media = try SceneMediaState(playback: .playing, title: "A", artist: "B",
                                                          duration: 1, position: 0, colors: [0, 0, 0, 0xFF00FF, 0])
            try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
            return track.at(0)
        }
        XCTAssertEqual(try sample(source), Vector(1, 0, 1, 0))
        XCTAssertThrowsError(try sample(source.replacingOccurrences(of: "textColor", with: "duration")))
    }
}
