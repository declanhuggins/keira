import XCTest
@testable import KEIRA

final class EditorSceneTextStyleTests: XCTestCase {
    func testTextFormattingPreservesBindingsAndFont() throws {
        var raw: [String: Any] = ["font": "fonts/titles.otf", "text": "Caption",
                                  "color": ["user": "accent", "value": "1 0 0 0.75"]]
        var style = EditorSceneTextStyle(object: raw)
        XCTAssertEqual(style.tint, SIMD3(1, 0, 0))
        style.tint = SIMD3(0.25, 0.5, 0)
        style.horizontal = .right
        style.vertical = .bottom
        style.anchor = .bottomright
        try style.apply(to: &raw)
        XCTAssertEqual(raw["horizontalalign"] as? String, "right")
        XCTAssertEqual(raw["verticalalign"] as? String, "bottom")
        XCTAssertEqual(raw["alignment"] as? String, "bottomright")
        XCTAssertEqual(raw["font"] as? String, "fonts/titles.otf")
        let wrapper = try XCTUnwrap(raw["color"] as? [String: String])
        XCTAssertEqual(wrapper["value"], "0.25 0.5 0.0 0.75")
        XCTAssertEqual(wrapper["user"], "accent")
        XCTAssertEqual(EditorSceneTextStyle(object: raw), style)
    }

    func testArrayColorsAndAutomaticAlignment() throws {
        var raw: [String: Any] = ["text": "Line", "horizontalalign": "left", "color": [0.5, 0.9, 0.7]]
        var style = EditorSceneTextStyle(object: raw)
        style.horizontal = nil
        style.tint = SIMD3(1, 0.25, 0)
        try style.apply(to: &raw)
        XCTAssertNil(raw["horizontalalign"])
        XCTAssertNil(raw["verticalalign"])
        XCTAssertEqual(raw["color"] as? [Double], [1, 0.25, 0])
        style.tint.z = .nan
        XCTAssertThrowsError(try style.apply(to: &raw))
    }
}
