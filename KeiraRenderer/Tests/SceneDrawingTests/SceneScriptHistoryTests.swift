// SPDX-License-Identifier: MIT

import CoreGraphics
import XCTest
@testable import SceneDrawing

final class SceneScriptHistoryTests: XCTestCase {
    private let audio = "const signal = engine.registerAudioBuffers(64);\n"

    private func run(_ source: String) throws -> (Int, Float) throws -> Double {
        let scene = SceneScripts(properties: [:], previous: nil)
        let slot = try scene.bind(audio + source, field: "alpha", base: .white, width: 1, overrides: [:])
        let clock = SceneWallClock(zone: .gmt)
        let size = CGSize(width: 100, height: 100)
        return { frame, level in
            let t = Double(frame) / 60
            clock.beginFrame(date: Date(timeIntervalSince1970: 1_700_000_000 + t))
            try scene.advance(time: t, canvas: size, size: size, pointer: nil,
                              spectrum: [Float](repeating: level, count: 128), clock: clock,
                              budget: ScriptBudget(duration: .seconds(10)))
            return slot.value.x
        }
    }

    func testRollingNonzeroMeanEvictionRollbackAndRewind() throws {
        let tick = try run("""
            let bank = [[], []];
            let levels = [0, 0];
            function mean(row) {
                let total = 0;
                let active = 0;
                for (let j = 0; j < row.length; j++) {
                    if (row[j] != 0) {
                        total += row[j];
                        active++;
                    }
                }
                total /= active;
                return total;
            }
            export function update() {
                for (let k = 0; k < 2; k++) {
                    levels[k] = signal.average[k];
                    bank[k].unshift(levels[k]);
                    if (bank[k].length > 160) bank[k].pop();
                }
                if (levels[0] == 1) return 1 / 0;
                return mean(bank[1]) || 0;
            }
            """)
        var samples = [Double]()
        for i in 0..<352 {
            let level = i % 3 == 0 ? 0.0 : (i < 160 ? 0.25 : 0.75)
            samples.append(level)
            let active = samples.suffix(160).filter { $0 != 0 }
            let expected = active.isEmpty ? 0 : active.reduce(0, +) / Double(active.count)
            XCTAssertEqual(try tick(i, Float(level)), expected, accuracy: 0.000001)
        }
        XCTAssertThrowsError(try tick(352, 1))
        XCTAssertEqual(try tick(353, 0), 0.75)
        XCTAssertEqual(try tick(0, 0.25), 0.25)
    }

    func testSparseReadPeakExclusionAndQueueOrder() throws {
        let tick = try run("""
            const rows = [[], []];
            let levels = [0, 0, 0];
            function greatest(values, skip) {
                let top = 0;
                for (var k = 0; k < values.length; k++) {
                    if (top < values[k] && k != skip) top = values[k];
                }
                return top;
            }
            export function update() {
                let recent = [];
                for (let i = 1; i < 3; i++) recent[i] = signal.average[i];
                levels[1] = recent[2];
                levels[2] = 1;
                rows[0].unshift(greatest(levels, 2));
                if (rows[0].length > parseInt('2 frames')) rows[0].pop();
                return recent[0] == undefined ? rows[0][rows[0].length - 1] : 0;
            }
            """)
        XCTAssertEqual(try tick(0, 0.25), 0.25)
        XCTAssertEqual(try tick(1, 0.5), 0.25)
        XCTAssertEqual(try tick(2, 0.75), 0.5)
    }

    func testNoCodeInTableLiteralsAndNoUnboundedQueue() throws {
        for literal in ["[[[]]]", "[[], engine.runtime]", "[0, 1 + 2]",
                        "[" + Array(repeating: "1", count: 65).joined(separator: ",") + "]"] {
            XCTAssertThrowsError(try run("let data = \(literal); export function update() { return 1; }"))
        }
        let tick = try run("""
            const bank = [[]];
            export function update() {
                bank[0].unshift(signal.average[0]);
                return bank[0][0];
            }
            """)
        for frame in 0..<64 { XCTAssertEqual(try tick(frame, 0.25), 0.25) }
        XCTAssertThrowsError(try tick(64, 0.25))
        XCTAssertEqual(try tick(0, 0.5), 0.5)
    }

    func testWindowRetentionAndIndexBounds() throws {
        var windows = ScriptHistoryWindows()
        var row = ScriptValue.samples([])
        for i in 0..<2048 { row = try windows.insert(Double(i), limit: 2048, row: row) }
        XCTAssertThrowsError(try windows.insert(1, limit: 2049, row: row))
        _ = try windows.insert(10, limit: 2048, row: row)
        XCTAssertEqual(try windows[0].sample(0), .number(10))
        XCTAssertEqual(try windows[0].sample(1), .number(2047))
        XCTAssertThrowsError(try windows[0].sample(64))
    }

    func testIntegerPrefixParsing() throws {
        XCTAssertEqual(try ScriptValue.parseInteger([.text("   -0xA9! ")]), .number(-169))
        XCTAssertEqual(try ScriptValue.parseInteger([.text("235 s")]), .number(235))
        XCTAssertEqual(try ScriptValue.parseInteger([.text("11"), .number(2)]), .number(3))
        XCTAssertEqual(try ScriptValue.parseInteger([.text("seconds")]), .missingNumber)
    }
}
