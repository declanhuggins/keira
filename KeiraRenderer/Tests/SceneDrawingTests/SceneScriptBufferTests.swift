// SPDX-License-Identifier: MIT

import CoreGraphics
import XCTest
@testable import SceneDrawing

final class SceneScriptBufferTests: XCTestCase {
    private let bounds = CGSize(width: 160, height: 90)

    private func attach(_ program: String) throws -> (Bindings, Track) {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let track = try bindings.track(["scale": ["script": program, "value": 1]], "scale", .white, count: 3)
        return (bindings, track)
    }

    private func tick(_ pair: (Bindings, Track), _ time: Double, spectrum: [Float] = []) throws -> Vector {
        try pair.0.beginFrame(time: time, canvas: bounds, size: bounds, pointer: nil, spectrum: spectrum)
        return pair.1.at(time)
    }

    func testFullResolutionSmoothingPersistsAndResetsOnRewind() throws {
        let pair = try attach("""
            const audio = engine.registerAudioBuffers(64);
            let history = makeBuffer(64);
            function makeBuffer(n, start = 0) {
                let values = [];
                for (let i = 0; i < n; i++) { values.push(start); }
                return values;
            }
            function average(...args) {
                let values = Array.isArray(args[0]) ? args[0] : args;
                return values.reduce((acc, sample) => acc + sample) / values.length;
            }
            export function update() {
                for (let i = 0; i < history.length; i++) {
                    history[i] += (audio.average[i] - history[i]) * 0.5;
                    history[i] = Math.min(1, history[i]);
                }
                return new Vec3(average(history), average(1, 3, 5), average(makeBuffer(4, 2)));
            }
            """)
        XCTAssertTrue(pair.0.usesSpectrum)
        let input = [Float](repeating: 1, count: 64) + [Float](repeating: 0, count: 64)
        XCTAssertEqual(try tick(pair, 0, spectrum: input), Vector(0.25, 3, 2, 1))
        XCTAssertEqual(try tick(pair, 1, spectrum: input).x, 0.375)
        XCTAssertEqual(try tick(pair, 2).x, 0.1875)
        XCTAssertEqual(try tick(pair, 0).x, 0)
    }

    func testInvalidWriteRollsBackTheWholeBuffer() throws {
        let pair = try attach("""
            let values = [];
            export function init() { values.push(0); }
            export function update() {
                for (let i = 0; i < (engine.runtime == 1 ? 2 : 1); i++) { values[i] += 1; }
                return values[0];
            }
            """)
        XCTAssertEqual(try tick(pair, 0).x, 1)
        XCTAssertThrowsError(try tick(pair, 1))
        XCTAssertEqual(try tick(pair, 2).x, 2)
    }

    func testLimitsNoNestedArraysNoDynamicReducersOrSharedBuffers() throws {
        for body in [
            "let buffer = []; for (let i = 0; i < 65; i++) { buffer.push(i); }",
            "let buffer = []; buffer.push(buffer);",
            "let buffer = []; buffer.push(1); shared.buffer = buffer;",
            "let buffer = []; buffer.push(1); return buffer[2];",
            "let buffer = []; buffer.push(1); for (let i = 0; i < 1; i++) { buffer[i] /= 0; }"
        ] {
            let pair = try attach("export function update() { \(body) }")
            XCTAssertThrowsError(try tick(pair, 0))
        }
        for program in [
            "export function update() { let a = []; return a.reduce((x,y) => eval(y)); }",
            "export function update() { let a = []; a[0] = 2; }",
            "export function update() { let a = [[], []]; }",
            "function f(...a, b) {} export function update() { return f(1); }",
            "function f(a = unknown()) {} export function update() { return f(); }",
            "function f(a, b = 3) {} export function update() { return f(); }"
        ] {
            XCTAssertThrowsError(try SceneScriptProgram(program))
        }
    }
}
