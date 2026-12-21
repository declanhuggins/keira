import XCTest
@testable import KEIRA

final class EditorSceneParticlesTests: XCTestCase {
    typealias Object = [String: Any]

    func testNullPlaceholdersDoNotHideEmitterOrDropUneditedData() throws {
        let raw: Object = ["image": NSNull(), "model": NSNull(), "particle": "fog.json",
                           "instanceoverride": NSNull(), "effects": NSNull()]
        let scene: Object = ["general": ["orthogonalprojection": ["width": 320, "height": 180]], "objects": [raw]]
        let parsed = try EditorSceneLayout(json: JSONSerialization.data(withJSONObject: scene))
        var layer = try XCTUnwrap(parsed.layers.first)
        XCTAssertEqual(layer.kind, "particle")
        XCTAssertTrue(layer.effects.editable)
        XCTAssertEqual(layer.particles.fields.count, EditorSceneParticles.Field.allCases.count)
        var copy = raw
        try layer.effects.apply(to: &copy)
        try layer.particles.apply(to: &copy)
        XCTAssertTrue(copy["effects"] is NSNull)
        XCTAssertTrue(copy["instanceoverride"] is NSNull)
        layer.particles.fields[.brightness]?.values = [1.5]
        try layer.particles.apply(to: &copy)
        XCTAssertEqual(copy["instanceoverride"] as? [String: Double], ["brightness": 1.5])
        XCTAssertTrue(copy["image"] is NSNull)
    }

    func testControlPointZeroStaysBoundToOrigin() throws {
        let layer: Object = ["particle": "stars.json", "instanceoverride": ["controlpoint0": "0 0 0",
                                                                               "controlpoint7": "1 2 3"]]
        XCTAssertEqual(EditorSceneParticles(object: layer).points.map(\.name), ["controlpoint7"])
    }

    func testOnlyTouchedValuesAreAddedToOneInstance() throws {
        var layer: Object = ["particle": "particles/leaves.json"]
        var settings = EditorSceneParticles(object: layer)
        try settings.apply(to: &layer)
        XCTAssertNil(layer["instanceoverride"])
        settings.fields[.rate]?.values = [0.25]
        settings.fields[.speed]?.values = [-2]
        settings.fields[.alpha]?.values = [0.75]
        try settings.apply(to: &layer)
        XCTAssertEqual(layer["instanceoverride"] as? [String: Double], ["rate": 0.25, "speed": -2, "alpha": 0.75])
        XCTAssertEqual(layer["particle"] as? String, "particles/leaves.json")
    }

    func testBindingsAnimationsAndUnknownKeysArePreserved() throws {
        var layer: Object = ["particle": "particles/snow.json", "instanceoverride": [
            "enabled": false, "count": ["user": "density", "value": 2],
            "size": ["animation": ["id": 5], "value": "0.5"],
            "colorn": "255 128 0", "controlpoint3": [20, 30, 40], "other": "opaque"
        ] as Object]
        var settings = EditorSceneParticles(object: layer)
        XCTAssertTrue(settings.fields[.count]?.bound == true)
        settings.enabled?.values = [1]
        settings.fields[.count]?.values = [3]
        settings.fields[.size]?.values = [1.25]
        settings.color?.values = [20, 80, 120]
        settings.points[0].values = [50, 80, 10]
        try settings.apply(to: &layer)
        let saved = try XCTUnwrap(layer["instanceoverride"] as? Object)
        XCTAssertEqual(saved["enabled"] as? Bool, true)
        XCTAssertEqual((saved["count"] as? Object)?["user"] as? String, "density")
        XCTAssertEqual((saved["count"] as? Object)?["value"] as? Double, 3)
        XCTAssertEqual((saved["size"] as? Object)?["animation"] as? [String: Int], ["id": 5])
        XCTAssertEqual((saved["size"] as? Object)?["value"] as? String, "1.25")
        XCTAssertEqual(saved["colorn"] as? String, "20.0 80.0 120.0")
        XCTAssertEqual(saved["controlpoint3"] as? [Double], [50, 80, 10])
        XCTAssertEqual(saved["other"] as? String, "opaque")
    }

    func testUnsupportedInputsAndOutOfBudgetValues() throws {
        var layer: Object = ["particle": "particle.json", "instanceoverride": ["count": ["unknown": true]]]
        var settings = EditorSceneParticles(object: layer)
        XCTAssertNil(settings.fields[.count])
        settings.fields[.size]?.values = [1_001]
        XCTAssertThrowsError(try settings.apply(to: &layer))
        settings.fields[.size]?.values = [0.5]
        settings.fields[.lifetime]?.values = [.nan]
        XCTAssertThrowsError(try settings.apply(to: &layer))
        XCTAssertTrue(EditorSceneParticles(object: ["image": "model.json"]).fields.isEmpty)
    }
}
