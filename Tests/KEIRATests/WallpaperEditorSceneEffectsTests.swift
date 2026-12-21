import XCTest
@testable import KEIRA

final class WallpaperEditorSceneEffectsTests: XCTestCase {
    typealias Object = [String: Any]

    func testPassEditsKeepBindingsTextureSlotsAndUnknownValues() throws {
        let data = Data(#"""
        {"effects":[{"id":51,"file":"effects/waterwaves/effect.json","visible":{"value":true,"user":"enabled"},
           "passes":[{"textures":[null,"mask"],"combos":{"NOISE":1},"constantshadervalues":{
             "speed":{"value":0.125,"user":"velocity","animation":{"id":23}},
             "color":"0.2 0.6 1","enabled":true,"offset":[1,-5],"custom":"sampler2D"}},
             {"constantshadervalues":{"speed":"4.5","unsupported":{"object":1}}}]}]}
        """#.utf8)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        var controls = EditorSceneEffects(object: object)
        XCTAssertEqual(controls.stack.first?.title, "Waterwaves")
        var effect = try XCTUnwrap(controls.stack.first)
        XCTAssertEqual(effect.parameters.map(\.name), ["color", "enabled", "offset", "speed", "speed"])
        XCTAssertEqual(effect.parameters[1].format, .boolean)
        XCTAssertEqual(effect.parameters[3].format, .scalar)
        XCTAssertTrue(effect.parameters[3].bound)
        effect.visible = false
        effect.parameters[0].values = [1, 0.5, 0]
        effect.parameters[1].values = [0]
        effect.parameters[2].values = [2, 3]
        effect.parameters[3].values = [-0.25]
        effect.parameters[4].values = [2.5]
        controls.stack[0] = effect
        try controls.apply(to: &object)
        let saved = try XCTUnwrap((object["effects"] as? [Object])?.first)
        XCTAssertEqual(saved["id"] as? Int, 51)
        let visibility = try XCTUnwrap(saved["visible"] as? Object)
        XCTAssertEqual(visibility["user"] as? String, "enabled")
        XCTAssertEqual(visibility["value"] as? Bool, false)
        let passes = try XCTUnwrap(saved["passes"] as? [Object])
        let textures = try XCTUnwrap(passes[0]["textures"] as? [Any])
        XCTAssertTrue(textures[0] is NSNull)
        XCTAssertEqual(textures[1] as? String, "mask")
        XCTAssertEqual(passes[0]["combos"] as? [String: Int], ["NOISE": 1])
        let values = try XCTUnwrap(passes[0]["constantshadervalues"] as? Object)
        XCTAssertEqual(values["enabled"] as? Bool, false)
        XCTAssertEqual(values["color"] as? String, "1.0 0.5 0.0")
        XCTAssertEqual(values["offset"] as? [Double], [2, 3])
        XCTAssertEqual(values["custom"] as? String, "sampler2D")
        let speed = try XCTUnwrap(values["speed"] as? Object)
        XCTAssertEqual(speed["value"] as? Double, -0.25)
        XCTAssertEqual(speed["user"] as? String, "velocity")
        XCTAssertEqual(speed["animation"] as? [String: Int], ["id": 23])
        let second = try XCTUnwrap(passes[1]["constantshadervalues"] as? Object)
        XCTAssertEqual(second["speed"] as? String, "2.5")
        XCTAssertEqual(second["unsupported"] as? [String: Int], ["object": 1])
        XCTAssertEqual(EditorSceneEffects(object: object).stack.first?.parameters.map(\.values),
                       effect.parameters.map(\.values))
    }

    func testReorderDuplicateAndRemovePreserveIndependentValuesAndIDs() throws {
        var object: Object = [:]
        var controls = EditorSceneEffects(object: object)
        let tint = try XCTUnwrap(EditorSceneEffects.presets.first { $0.title == "Tint" })
        controls.insert(tint, at: 0)
        controls.insert(controls.stack[0], at: 1)
        controls.stack[0].parameters[0].values = [0.125]
        controls.stack.swapAt(0, 1)
        try controls.apply(to: &object)
        let saved = EditorSceneEffects(object: object)
        XCTAssertEqual(saved.stack.map(\.instance), [2, 1])
        XCTAssertEqual(saved.stack.map { $0.parameters[0].values }, [[0.6], [0.125]])
        controls.stack.removeAll()
        try controls.apply(to: &object)
        XCTAssertEqual((object["effects"] as? [Object])?.count, 0)
    }

    func testEmbeddedMaterialAndLayerOverridesAreIndependent() throws {
        let passes = [["constantshadervalues": ["brightness": 1]]]
        var object: Object = ["passes": passes, "material": ["passes": passes],
                              "effects": ["unrecognized", "preserve"]]
        var controls = EditorSceneEffects(object: object)
        XCTAssertFalse(controls.canAdd)
        controls.passes[0].values = [0.9]
        controls.material[0].values = [1.4]
        try controls.apply(to: &object)
        let saved = EditorSceneEffects(object: object)
        XCTAssertEqual(saved.passes.first?.values, [0.9])
        XCTAssertEqual(saved.material.first?.values, [1.4])
        XCTAssertEqual(object["effects"] as? [String], ["unrecognized", "preserve"])
    }

    func testMissingOverridesRemainAbsentUntilExplicitlyAdded() throws {
        var object: Object = ["effects": [["file": "effects/blur/effect.json"]]]
        var controls = EditorSceneEffects(object: object)
        try controls.apply(to: &object)
        XCTAssertNil((object["effects"] as? [Object])?.first?["passes"])
        let second = try XCTUnwrap(controls.stack.first?.available.firstIndex { $0.pass == 1 })
        controls.stack[0].addParameter(second)
        try controls.apply(to: &object)
        let saved = EditorSceneEffects(object: object)
        XCTAssertEqual(saved.stack.first?.parameters.first?.pass, 1)
        XCTAssertEqual(saved.stack.first?.parameters.first?.values, [3, 3])
    }

    func testUseConstantRemovesOnlyTheSelectedBinding() throws {
        let constants: Object = ["strength": ["user": "power", "script": "authored", "value": 0.2, "unknown": 1],
                                 "speed": ["user": "speed", "value": 0.5]]
        var object: Object = ["effects": [["file": "effects/shake/effect.json",
                                          "passes": [["constantshadervalues": constants]]] as Object]]
        var controls = EditorSceneEffects(object: object)
        controls.stack[0].parameters[1].unlink = true
        try controls.apply(to: &object)
        let effect = try XCTUnwrap((object["effects"] as? [Object])?.first)
        let pass = try XCTUnwrap((effect["passes"] as? [Object])?.first)
        let values = try XCTUnwrap(pass["constantshadervalues"] as? Object)
        XCTAssertEqual(values["strength"] as? [String: Double], ["value": 0.2, "unknown": 1])
        XCTAssertEqual((values["speed"] as? Object)?["user"] as? String, "speed")
    }

    func testStockEffectTemplatesRoundTripThroughEmptyStack() throws {
        var files = Set<String>()
        for effect in EditorSceneEffects.presets {
            var layer: Object = ["effects": NSNull()]
            var settings = EditorSceneEffects(object: layer)
            settings.insert(effect, at: 0)
            try settings.apply(to: &layer)
            let saved = try XCTUnwrap((layer["effects"] as? [Object])?.first)
            let file = try XCTUnwrap(saved["file"] as? String)
            XCTAssertTrue(files.insert(file).inserted, file)
            let passes = try XCTUnwrap(saved["passes"] as? [Object])
            XCTAssertFalse(passes.isEmpty)
            XCTAssertEqual(EditorSceneEffects(object: layer).stack.first?.parameters, effect.parameters)
            switch file {
            case "effects/colorkey/effect.json":
                let values = try XCTUnwrap(passes.first?["constantshadervalues"] as? Object)
                XCTAssertEqual(values["alpha"] as? Int, 0)
            case "effects/shake/effect.json":
                let textures = try XCTUnwrap(passes[0]["textures"] as? [Any])
                XCTAssertEqual(textures.last as? String, "util/white")
            case "effects/waterwaves/effect.json":
                XCTAssertEqual(effect.parameters.first { $0.name == "scale" }?.values, [200])
            case "effects/cursorripple/effect.json": XCTAssertEqual(passes.count, 3)
            case "effects/shine/effect.json", "effects/localcontrast/effect.json":
                let count = file == "effects/shine/effect.json" ? 5 : 4
                XCTAssertEqual(passes.count, count)
                let vertical = try XCTUnwrap(passes.dropLast().last?["combos"] as? Object)
                XCTAssertEqual(vertical["VERTICAL"] as? Int, 1)
            default: break
            }
        }
        XCTAssertTrue(files.contains("effects/watercaustics/effect.json"))
        XCTAssertTrue(files.contains("effects/cloudmotion/effect.json"))
        XCTAssertTrue(files.contains("effects/lightshafts/effect.json"))
        XCTAssertTrue(files.contains("effects/shine/effect.json"))
        XCTAssertTrue(files.contains("effects/localcontrast/effect.json"))
    }

    func testInvalidNumbersAndUnboundedDuplicationAreRejected() throws {
        var object: Object = [:]
        var controls = EditorSceneEffects(object: object)
        let template = try XCTUnwrap(EditorSceneEffects.presets.first)
        for _ in 0...40 { controls.insert(template, at: 0) }
        XCTAssertEqual(controls.stack.count, 32)
        controls.stack[0].parameters[0].values = [.infinity]
        XCTAssertThrowsError(try controls.apply(to: &object))
    }
}
