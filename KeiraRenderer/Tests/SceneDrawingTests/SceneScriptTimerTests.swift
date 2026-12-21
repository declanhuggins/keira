// SPDX-License-Identifier: MIT

import CoreGraphics
import XCTest
@testable import SceneDrawing

final class SceneScriptTimerTests: XCTestCase {
    private func fixture(_ source: String) throws -> (Bindings, Track) {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let object: Object = ["alpha": ["value": 0, "script": source]]
        return (bindings, try bindings.track(object, "alpha", .zero))
    }

    private func tick(_ pair: (Bindings, Track), _ time: Double) throws -> Double {
        try pair.0.beginFrame(time: time, canvas: .zero, size: .zero, pointer: nil)
        return pair.1.at(time).x
    }

    func testTimeoutCapturesLocalsAndRunsOnTheSceneClock() throws {
        let pair = try fixture("""
            let count = 0;
            function bump() { count += 1; }
            export function init() {
                const amount = 4;
                engine.setTimeout(bump);
                engine.setTimeout(() => { count += amount; }, 250);
            }
            export function update() { return count; }
            """)
        XCTAssertEqual(try tick(pair, 0), 0)
        XCTAssertEqual(try tick(pair, 0), 0)
        XCTAssertEqual(try tick(pair, 0.125), 1)
        XCTAssertEqual(try tick(pair, 0.25), 5)
        XCTAssertEqual(try tick(pair, 9), 5)
        XCTAssertEqual(try tick(pair, 0), 0)
        XCTAssertEqual(try tick(pair, 0.25), 5)
    }

    func testIntervalCoalescesMissedTicksAndCanCancelItself() throws {
        let pair = try fixture("""
            let count = 0, stop;
            export function init() {
                let skip = engine.setTimeout(() => { count = 999; }, 125);
                skip();
                stop = engine.setInterval(() => { count++; if (count == 3) stop(); }, 250);
            }
            export function update() { return count; }
            """)
        XCTAssertEqual(try tick(pair, 0), 0)
        XCTAssertEqual(try tick(pair, 0.125), 0)
        XCTAssertEqual(try tick(pair, 0.25), 1)
        XCTAssertEqual(try tick(pair, 1_000_000.125), 2)
        XCTAssertEqual(try tick(pair, 1_000_000.25), 3)
        XCTAssertEqual(try tick(pair, 1_000_001), 3)
    }

    func testEarlierCallbacksCanCancelLaterOnesAndErrorsRollBack() throws {
        let pair = try fixture("""
            let later;
            export function init() {
                engine.setTimeout(() => { later(); thisLayer.alpha = 0.75; }, 100);
                later = engine.setTimeout(() => { thisLayer.alpha = 1; }, 100);
            }
            export function update(v) {
                if (engine.runtime == 1) return 1 / 0;
                return v;
            }
            """)
        XCTAssertEqual(try tick(pair, 0), 0)
        XCTAssertThrowsError(try tick(pair, 1))
        XCTAssertEqual(pair.1.at(1).x, 0)
        XCTAssertEqual(try tick(pair, 2), 0.75)
    }

    func testTimerLimitsAndNoDynamicCalls() throws {
        for source in [
            "let cancel = engine.setTimeout(() => {}, 10); export function init() {}",
            "export function init() { engine.setInterval(() => {}); }",
            "export function init() { engine.setTimeout(unknown, 50); }",
            "export function init() { engine.setTimeout(() => { engine.setTimeout(() => {}); }); }",
            "export function init() { let f = 3; f(); }",
            "export function init() { let eval = engine.setTimeout(() => {}); eval(); }"
        ] {
            XCTAssertThrowsError(try SceneScriptProgram(source))
        }
        let invalid = try fixture("""
            export function init() {
                for (let i = 0; i < 17; i++) engine.setTimeout(() => {}, 1000);
            }
            """)
        XCTAssertThrowsError(try tick(invalid, 0))
        let zero = try fixture("""
            export function init() {
                const handle = engine.setInterval(() => { thisLayer.alpha = 1; }, 0);
                return handle == null ? 0.5 : 1;
            }
            """)
        XCTAssertEqual(try tick(zero, 1), 0.5)
        XCTAssertEqual(try tick(zero, 2), 0.5)
    }
}
