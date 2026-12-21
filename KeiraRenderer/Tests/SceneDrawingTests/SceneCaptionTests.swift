// SPDX-License-Identifier: MIT

import CoreText
import XCTest
@testable import SceneDrawing

final class SceneCaptionTests: XCTestCase {
    func testClockRowLimitAppliesToExplicitAndWrappedRows() throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        func caption(_ value: String, rows: Int, dots: Bool = false, width: Double = 200) throws -> CGRect {
            let track = SceneTextTrack(initial: value, script: nil)
            return try SceneCaption(track, font: font, maxWidth: Track(Vector(repeating: width)),
                                    maxRows: Track(Vector(repeating: Double(rows))), ellipsis: dots).image().extent
        }
        let clock = try caption("13:43", rows: 1)
        XCTAssertEqual(try caption("13:43\nDec. 13", rows: 1), clock)
        XCTAssertEqual(try caption("13:43", rows: 1, dots: true), clock)
        XCTAssertGreaterThan(try caption("13:43\nDec. 13", rows: 1, dots: true).width, clock.width)
        XCTAssertEqual(try caption("13:43\r\nDec. 13", rows: 3).height, 2 * clock.height)
        let wrapped = try caption("One two three four\nfive", rows: 2, dots: true, width: 50)
        XCTAssertEqual(wrapped.height, 2 * clock.height)
        XCTAssertLessThanOrEqual(wrapped.width, 50)
        XCTAssertThrowsError(try caption(String(repeating: "x\n", count: 65), rows: 1))
    }

    func testScriptedRowCountRefreshesCachedCaption() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let property: Object = ["value": 1, "script": "export function update() { return 2; }"]
        let rows = try bindings.track(["maxrows": property], "maxrows", .white)
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let caption = try SceneCaption(SceneTextTrack(initial: "One\nTwo\nThree", script: nil),
                                       font: font, maxRows: rows)
        let initial = try caption.image()
        try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
        let current = try caption.image()
        XCTAssertEqual(current.extent.height, initial.extent.height * 2)
        XCTAssertTrue(try caption.image() === current)
    }

    func testScriptedWidthReflowsWithoutChangingTextAndCachesTheResult() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let property: Object = ["value": 500, "script": "export function update() { return 60; }"]
        let width = try bindings.track(["maxwidth": property], "maxwidth", .white)
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let caption = try SceneCaption(SceneTextTrack(initial: "One two three four", script: nil),
                                       font: font, maxWidth: width)
        let initial = try caption.image()
        try bindings.beginFrame(time: 0, canvas: .zero, size: .zero, pointer: nil)
        let wrapped = try caption.image()
        XCTAssertGreaterThan(initial.extent.width, 60)
        XCTAssertLessThanOrEqual(wrapped.extent.width, 60)
        XCTAssertGreaterThan(wrapped.extent.height, initial.extent.height)
        XCTAssertTrue(try caption.image() === wrapped)
        XCTAssertFalse(try caption.image(horizontal: "right") === wrapped)
    }

    func testWrappedLinesShareTheExplicitNewlineLimit() throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let track = SceneTextTrack(initial: String(repeating: "字 ", count: 100), script: nil)
        XCTAssertThrowsError(try SceneCaption(track, font: font, maxWidth: Track(Vector(repeating: 20)))) { error in
            guard case SceneDrawingError.budget("text line count") = error else { return XCTFail(error.localizedDescription) }
        }
    }
}
