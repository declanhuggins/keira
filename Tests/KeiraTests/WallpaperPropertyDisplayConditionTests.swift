import XCTest
@testable import Keira

final class WallpaperPropertyDisplayConditionTests: XCTestCase {
    func testDocumentedBooleanAndComboConditions() {
        let values: [String: JSONValue] = [
            "show_clock": .bool(true),
            "clock_mode": .string("24h"),
        ]
        XCTAssertTrue(WallpaperPropertyDisplayCondition.isVisible(
            "show_clock.value == true && clock_mode.value == \"24h\"", values: values
        ))
        XCTAssertFalse(WallpaperPropertyDisplayCondition.isVisible(
            "show_clock.value == false || clock_mode.value != '24h'", values: values
        ))
    }

    func testMissingValueHidesSupportedConditionButUnsupportedSyntaxFailsVisible() {
        XCTAssertFalse(WallpaperPropertyDisplayCondition.isVisible(
            "missing.value == true", values: [:]
        ))
        XCTAssertTrue(WallpaperPropertyDisplayCondition.isVisible(
            "runArbitraryCode()", values: [:]
        ))
    }

    func testBooleanCoercionPrecedenceAndStrictComparisons() {
        let values: [String: JSONValue] = [
            "audio": .bool(true), "clock": .bool(false), "mode": .string("10"), "n": .number(3),
        ]
        func visible(_ expression: String) -> Bool {
            WallpaperPropertyDisplayCondition.isVisible(expression, values: values)
        }
        XCTAssertTrue(visible("audio.value || missing.value"))
        XCTAssertTrue(visible("missing.value || audio.value"))
        XCTAssertTrue(visible("!missing.value"))
        XCTAssertTrue(visible("missing.value != true"))
        XCTAssertTrue(visible("missing.value == null"))
        XCTAssertFalse(visible("missing.value === null"))
        XCTAssertFalse(visible("missing.value < 2"))
        XCTAssertFalse(visible("clock.value"))
        XCTAssertFalse(visible("!audio.value"))
        XCTAssertTrue(visible("audio.value == 1 && clock.value == 0"))
        XCTAssertFalse(visible("mode.value > 4 && mode.value < 9"))
        XCTAssertTrue(visible("!(mode.value <= 9 || clock.value) && n.value >= 3"))
        XCTAssertFalse(visible("(audio.value || clock.value) && clock.value"))
        XCTAssertTrue(visible("audio.value || clock.value && clock.value"))
        XCTAssertFalse(visible("mode.value === 10"))
        XCTAssertTrue(visible("mode.value !== 10"))
        XCTAssertFalse(visible("mode.value == '010'"))
        XCTAssertFalse(visible("mode.value == 'a && b'"))
        XCTAssertTrue(visible("clock.value || unsupported()"))
        XCTAssertTrue(visible(String(repeating: "!", count: 1000) + "clock.value"))
    }

    func testSliderDefaultsFollowPrecisionAndExplicitStep() {
        let precision = WallpaperProperty(
            id: "p", title: "P", kind: .slider,
            rawConfiguration: ["precision": .number(3)]
        )
        let explicit = WallpaperProperty(
            id: "e", title: "E", kind: .slider,
            rawConfiguration: ["precision": .number(2), "step": .number(0.25)]
        )
        XCTAssertEqual(precision.sliderStep, 0.001, accuracy: 0.000_001)
        XCTAssertEqual(explicit.sliderStep, 0.25)
    }

    func testWallpaperEngineSliderFractionUsesAuthoredDecimalCount() {
        let whole = WallpaperProperty(
            id: "image", title: "Image index", kind: .slider,
            rawConfiguration: ["precision": .number(3), "fraction": .bool(false), "step": .number(0.25)]
        )
        let fractional = WallpaperProperty(
            id: "speed", title: "Speed", kind: .slider,
            rawConfiguration: ["precision": .number(3), "fraction": .bool(true)]
        )
        XCTAssertEqual(whole.sliderPrecision, 0)
        XCTAssertEqual(whole.sliderStep, 1)
        XCTAssertEqual(fractional.sliderPrecision, 2)
        XCTAssertEqual(fractional.sliderStep, 0.01, accuracy: 0.000_001)
    }
}
