// SPDX-License-Identifier: MIT

import CoreGraphics
import XCTest
@testable import SceneDrawing

final class SceneScriptScopeTests: XCTestCase {
    private func run(_ source: String, at times: [TimeInterval] = [0]) throws -> [String] {
        let bindings = try Bindings([:], sceneScriptEnabled: true,
                                    clock: SceneWallClock(zone: try XCTUnwrap(TimeZone(secondsFromGMT: 0))))
        let label = try bindings.textTrack(["value": "<Time and Date>", "script": source])
        return try times.map { time in
            try bindings.beginFrame(time: time, canvas: .zero, size: .zero, pointer: nil,
                                    date: Date(timeIntervalSince1970: time))
            return label.value
        }
    }

    func testClockBranchesRedeclareTheUpdateParameter() throws {
        let result = try run("""
            export function update(value) {
                const now = new Date();
                const hour = now.getHours();
                if (hour < 10) {
                    var value = "0" + hour;
                } else {
                    var value = "" + hour;
                }
                return value + ":" + now.getMinutes();
            }
            """, at: [7 * 3600 + 42 * 60, 17 * 3600 + 15 * 60])
        XCTAssertEqual(result, ["07:42", "17:15"])
    }

    func testHoistingPreservesParametersAndOnlyRunsSelectedInitializers() throws {
        XCTAssertEqual(try run("""
            var label = "outer";
            var label;
            function format(value) {
                var value;
                const before = typeof label;
                if (false) { var label = 1 / 0; }
                { var label = value; }
                if (true) { let label = "block"; label += "!"; }
                return before + "/" + label;
            }
            export function update() { return format("inner") + "/" + label; }
            """), ["undefined/inner/outer"])
    }

    func testLoopCounterAndLocalsPersistOnlyForVar() throws {
        XCTAssertEqual(try run("""
            export function update() {
                for (var i = 0; i < 3; ++i) { var last = i; }
                for (let i = 0; i < 1; ++i) { let last = 99; }
                return "" + i + "/" + last;
            }
            """), ["3/2"])
        XCTAssertThrowsError(try run("export function update() { for (var i=0; i<3; i++) { i=0; } }"))
        XCTAssertThrowsError(try run("export function update() { if (true) { let label = 'local'; } return label; }"))
        XCTAssertThrowsError(try run("export function update(value) { const value = 'duplicate'; return value; }"))
    }

    func testCallbacksHoistIntoTheirOwnFunction() throws {
        XCTAssertEqual(try run("""
            let result = "";
            export function init() {
                var label = "outer";
                const parts = ["a", "b"];
                parts.forEach((item) => {
                    if (true) { var label = item; }
                    result += label;
                });
                result += label;
                engine.setTimeout(() => {
                    if (true) { var label = "later"; }
                    result += label;
                }, 50);
            }
            export function update() { return result; }
            """, at: [0, 0.1]), ["abouter", "abouterlater"])
    }
}
