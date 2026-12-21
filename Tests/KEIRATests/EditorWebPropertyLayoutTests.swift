import XCTest
@testable import KEIRA

final class EditorWebPropertyLayoutTests: XCTestCase {
    typealias Layout = EditorWebPropertyLayout
    private let manifest = #"""
    {
      "title": "Clock", "type": "web", "file": "index.html", "extra": 123,
      "general": {"properties": {
        "show": {"type": "bool", "value": true, "index": 3},
        "style": {"type": "combo", "index": 4, "text": "Style", "value": "digital",
                  "options": [{"label": "Digital", "value": "digital", "custom": 123},
                              {"label": "Analog", "value": 1}]},
        "speed": {"type": "slider", "value": 30, "index": 5, "displaycondition": "show.value"},
        "caption": {"type": "textinput", "index": 6, "value": ""}
      }}
    }
    """#

    func testGroupLabelsAndConditionsSurviveExportAndMatchDesktopVisibility() throws {
        var layout = try Layout(manifest)
        var group = Layout.Edit()
        group.type = .group
        group.open = true
        group.label = "Clock Options"
        group.key = "clock"
        group.match = .all
        group.rules = [Layout.Rule(layout.items[0])]
        layout = try Layout(layout.applying(group))
        XCTAssertEqual(layout.items.map(\.id), ["show", "style", "speed", "caption", "clock", "clock_end"])
        var style = Layout.Edit(layout.items[1])
        style.group = "clock"
        style.label = "Clock Style"
        style.choiceLabels[0] = "24 Hour"
        layout = try Layout(layout.applying(style))

        var edit = Layout.Edit()
        edit.group = "clock"
        edit.type = .bool
        edit.key = "seconds"
        edit.label = "Display seconds"
        edit.match = .all
        edit.rules = [Layout.Rule(layout.items[0]), Layout.Rule(layout.items[4])]
        let result = try layout.applying(edit)
        let resumed = try Layout(result).edit(for: "seconds")
        XCTAssertEqual(resumed.match, .all)
        XCTAssertEqual(resumed.rules.map(\.key), ["show", "style"])
        try withTemporaryDirectory { directory in
            try writeUTF8(result, to: directory.appendingPathComponent("project.json"))
            try writeUTF8("<html></html>", to: directory.appendingPathComponent("index.html"))
            let properties = try ProjectParser().parse(directoryURL: directory).properties
            XCTAssertEqual(properties.map(\.id), ["show", "speed", "caption", "clock", "style", "seconds", "clock_end"])
            XCTAssertEqual(properties[3].rawConfiguration["open"], .bool(true))
            XCTAssertEqual(properties[3].displayCondition, "show.value == true")
            XCTAssertEqual(properties[4].title, "Clock Style")
            XCTAssertEqual(properties[4].options.first?.label, "24 Hour")
            XCTAssertEqual(properties[4].options.first?.value, .string("digital"))
            let condition = try XCTUnwrap(properties[5].displayCondition)
            XCTAssertEqual(condition, #"show.value == true && style.value == "digital""#)
            XCTAssertTrue(WallpaperPropertyDisplayCondition.isVisible(condition, values: layout.defaults))
            var changed = layout.defaults
            changed["style"] = .number(1)
            XCTAssertFalse(WallpaperPropertyDisplayCondition.isVisible(condition, values: changed))
            XCTAssertTrue(result.contains("\"custom\""))
            XCTAssertTrue(result.contains("\"extra\""))
        }
    }

    func testRuleOperandsAreTypedEscapedAndBounded() throws {
        let layout = try Layout(manifest)
        var edit = Layout.Edit()
        edit.key = "result"
        edit.match = .any
        var slider = Layout.Rule(layout.items[2])
        slider.comparison = .atLeast
        slider.operand = "35"
        var caption = Layout.Rule(layout.items[3])
        caption.operand = #"\test" || show.value == true || "second"#
        edit.rules = [slider, caption]
        let expression = try XCTUnwrap(layout.condition(edit))
        XCTAssertFalse(WallpaperPropertyDisplayCondition.isVisible(expression, values: layout.defaults))
        var changed = layout.defaults
        changed["caption"] = .string(caption.operand)
        XCTAssertTrue(WallpaperPropertyDisplayCondition.isVisible(expression, values: changed))
        changed["speed"] = .number(37)
        changed["caption"] = .string("")
        XCTAssertTrue(WallpaperPropertyDisplayCondition.isVisible(expression, values: changed))
        edit.rules[0].operand = "nan"
        XCTAssertThrowsError(try layout.condition(edit))
        edit.rules = Array(repeating: caption, count: 13)
        XCTAssertThrowsError(try layout.condition(edit))
        edit.rules = [caption]
        edit.rules[0].operand = String(repeating: "X", count: 513)
        XCTAssertThrowsError(try layout.condition(edit))
        edit.key = "caption"
        edit.rules = [caption]
        XCTAssertThrowsError(try layout.condition(edit))
    }

    func testExistingConditionIsPreservedUntilReplacedAndPairedGroupIsAtomic() throws {
        let layout = try Layout(manifest)
        var edit = layout.edit(for: "speed")
        XCTAssertEqual(edit.match, .keep)
        edit.label = "Rate"
        let kept = try Layout(layout.applying(edit))
        XCTAssertEqual(kept.items[2].condition, "show.value")
        edit.match = .always
        XCTAssertNil(try Layout(layout.applying(edit)).items[2].condition)
        edit.group = "missing"
        XCTAssertThrowsError(try layout.applying(edit))
        var group = Layout.Edit()
        group.type = .group
        group.key = "clock"
        let duplicate = try EditorWebPropertyTemplate.groupend.inserting(key: "clock_end", label: "", in: manifest)
        XCTAssertThrowsError(try Layout(duplicate).applying(group))
    }
}
