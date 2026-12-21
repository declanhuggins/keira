import XCTest
@testable import Keira

final class EditorSceneLightTests: XCTestCase {
    typealias Object = [String: Any]
    private let json = Data(#"""
    {"general":{"orthogonalprojection":{"width":800,"height":600}},
     "camera":{"eye":"0 0 1","up":"0 1 0"},
     "objects":[{"model":"a","lighting":true}]}
    """#.utf8)

    func testLightTypesAndTransformsSurviveReopen() throws {
        let layout = try EditorSceneLayout(json: json)
        var layers = layout.layers
        for (index, kind) in EditorSceneLight.Kind.allCases.enumerated() {
            var layer = layout.newLight(id: index + 1, objectID: index + 10, kind: kind)
            layer.origin = CGPoint(x: 42, y: 50)
            layer.rotation = 17
            layer.light.pitch = -12
            layer.light.yaw = 25
            layer.light.tint = SIMD3(0.32, 0.75, 1)
            layer.light.shadow = 0.25
            layer.light.volume = 1.8
            layers.append(layer)
        }
        let result = try layout.applying(layers, to: json)
        let opened = try EditorSceneLayout(json: result)
        for (index, layer) in opened.layers.enumerated().dropFirst() {
            let source = layers[index]
            XCTAssertEqual(layer.kind, "light")
            XCTAssertEqual(layer.light.kind, source.light.kind)
            XCTAssertEqual(layer.origin, source.origin)
            XCTAssertEqual(layer.light.depth, source.light.depth)
            XCTAssertEqual(layer.light.pitch, -12, accuracy: 0.0001)
            XCTAssertEqual(layer.light.yaw, 25, accuracy: 0.0001)
            XCTAssertEqual(try XCTUnwrap(layer.rotation), 17, accuracy: 0.0001)
            XCTAssertEqual(layer.light.tint, source.light.tint)
            XCTAssertEqual(layer.light.shadow, 0.25)
            XCTAssertEqual(layer.light.volume, 1.8)
            XCTAssertEqual(layer.light.endpoint, source.light.endpoint)
        }
        for i in 0..<13 { layers.append(layout.newLight(id: i + 10, objectID: i + 20, kind: .point)) }
        XCTAssertThrowsError(try layout.applying(layers, to: json))
    }

    func testNestedLightKeepsTypeAliasUserBindingsAndExtraFields() throws {
        var object: Object = [
            "light": ["type": "lspot", "intensity": ["value": 1.2, "user": "key"], "radius": 123, "future": 7],
            "color": ["value": [0.2, 0.4, 1, 0.75], "user": "tint"],
            "origin": ["value": [30, 40, 50], "script": "foreign"]
        ]
        let original = EditorSceneLight(object: object)
        XCTAssertEqual(original.kind, .spot)
        var light = original
        light.intensity = 4
        light.depth = 185
        light.range = 725
        light.tint = SIMD3(1, 0, 1)
        try light.apply(to: &object, original: original, angleUnit: 1)
        let source = try XCTUnwrap(object["light"] as? Object)
        XCTAssertEqual(source["type"] as? String, "lspot")
        XCTAssertEqual(source["future"] as? Int, 7)
        XCTAssertEqual((source["intensity"] as? Object)?["user"] as? String, "key")
        XCTAssertEqual((source["intensity"] as? Object)?["value"] as? Double, 4)
        XCTAssertEqual(source["radius"] as? Double, 725)
        XCTAssertNil(source["range"])
        XCTAssertEqual((object["origin"] as? Object)?["value"] as? [Double], [30, 40, 185])
        XCTAssertEqual((object["origin"] as? Object)?["script"] as? String, "foreign")
        XCTAssertEqual((object["color"] as? Object)?["user"] as? String, "tint")
        XCTAssertEqual((object["color"] as? Object)?["value"] as? [Double], [1, 0, 1, 0.75])
        light.shadow = .infinity
        XCTAssertThrowsError(try light.apply(to: &object, original: original, angleUnit: 1))
    }
}
