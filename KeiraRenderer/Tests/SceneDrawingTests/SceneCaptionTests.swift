// SPDX-License-Identifier: MIT

import CoreText
import XCTest
@testable import SceneDrawing

final class SceneCaptionTests: XCTestCase {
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
