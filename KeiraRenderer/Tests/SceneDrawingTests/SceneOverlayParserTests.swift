// SPDX-License-Identifier: MIT

import XCTest
@testable import SceneDrawing

final class SceneOverlayParserTests: XCTestCase {
    func testControllerPreservesOrderAndCollectsStaticSharedFields() throws {
        let program = try OverlayProgram("""
            'use strict'
            export var scriptProperties = createScriptProperties()
                .addSlider({name:'steps', value:3, min:1, max:6}).finish();
            var total, cursor = 0;
            export function init(value) {
                shared.levels = [0, 1, 2];
                return value;
            }
            export function update(value) {
                function adjust(n = 2) { return n * 2; }
                for (var i = 0; i < scriptProperties.steps; i++) {
                    shared.levels[i] += adjust(i);
                }
                switch (cursor) {
                case 0: shared.label = 'start'; break;
                default: shared.label = 'end';
                }
                return total = value + shared.levels[cursor] * 3;
            }
            """)
        XCTAssertEqual(program.sharedNames, ["levels", "label"])
        XCTAssertEqual(program.globals.count, 3)
        XCTAssertEqual(Set(program.functions.keys), ["init", "update", "adjust"])
        let helper = try XCTUnwrap(program.functions["adjust"])
        guard case .branch(.binary("==", .name("n"), .missing), _, _) = helper.body.first else {
            return XCTFail("Missing default argument")
        }
        let body = try XCTUnwrap(program.functions["update"]?.body)
        guard body.count == 3,
              case .loop(_, _, .postfix(.name("i"), "++")?, _) = body[0],
              case .selection(.name("cursor"), let cases) = body[1],
              case .result(.assign(.name("total"), "=", .binary("+", _, .binary("*", _, .number(3))))?) = body[2]
        else { return XCTFail("Controller expression order changed") }
        XCTAssertEqual(cases.count, 2)
        XCTAssertNil(cases.last?.0)
    }

    func testBareDateConstructorAndMediaPatternAreData() throws {
        let program = try OverlayProgram(#"""
            var stamp = new Date
            export function mediaPropertiesChanged(e) {
                shared.label = e.title.replace(/[a-z]/g, '*');
            }
            """#)
        guard case .declare("stamp", .call(.name("Date"), let args)?) = program.globals.first,
              case .expression(.assign(_, "=", .call(_, let filter))) = program.functions["mediaPropertiesChanged"]?.body.first,
              case .text("/[a-z]/g") = filter.first else { return XCTFail("Unexpected controller AST") }
        XCTAssertTrue(args.isEmpty)
    }

    func testRejectsDynamicAccessUnboundedLoopsAndUnknownCalls() {
        for body in ["shared[k] = true;", "var alias = shared;", "obj[key]();", "fetch('https://invalid.test');",
                     "new Function('');", "console.log('x');", "for (;;) {}", "while (true) {}",
                     "for(i = 0; i < 8; j++) {}", "break;", "continue;", "return 1e999;"] {
            XCTAssertThrowsError(try OverlayProgram("function f(k) { \(body) }"), body)
        }
        XCTAssertThrowsError(try OverlayProgram("function a(){b()} function b(){a()}"))
        XCTAssertThrowsError(try OverlayProgram("function a(){} function a(){}"))
        XCTAssertThrowsError(try OverlayProgram("function f(){ return 'unfinished; }"))
    }

    func testLimitsAreIndependentOfRuntimeBranches() {
        for text in [String(repeating: " ", count: 65_537), "/*",
                     "function f(){/*" + String(repeating: " ", count: 16_384) + "*/}",
                     "function f(){" + String(repeating: "x++;", count: 700) + "}",
                     "function f(){ if(false) return " + String(repeating: "!", count: 40) + "x; }",
                     "function f(){ return x" + String(repeating: ".x", count: 300) + "; }",
                     "function f(){ var a=[" + String(repeating: "0,", count: 129) + "]; }"] {
            XCTAssertThrowsError(try OverlayProgram(text))
        }
    }
}
