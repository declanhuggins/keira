import XCTest
@testable import Keira

final class EditorSceneScriptTests: XCTestCase {
    typealias Object = [String: Any]

    private let json = Data(#"""
    {"general":{"orthogonalprojection":{"width":800,"height":600}},"objects":[
      {"image":"models/a.json","origin":"25 10 -7","alpha":0.75,"brightness":{"user":"exposure","value":1}},
      {"text":"Hello","textOptions":{"unknown":true}}
    ]}
    """#.utf8)

    func testTemplatesParseWithoutEvaluationAndRejectSyntaxErrors() throws {
        for field in EditorSceneScripts.Field.allCases {
            XCTAssertNoThrow(try EditorScriptSyntax.check(field.starter.code), field.rawValue)
        }
        // This throws if it is ever executed.
        XCTAssertNoThrow(try EditorScriptSyntax.check("throw Error('do not run'); export function update(value) { return value; }"))
        for invalid in [
            "export function update(value) { return 1 + ; }",
            "/* export function update() {} */",
            "export function update(value) { return fetch('anything'); }",
            "export function update() {} export function update() {}",
            String(repeating: " ", count: 16_385)
        ] { XCTAssertThrowsError(try EditorScriptSyntax.check(invalid)) }
    }

    func testBindingRoundTripRetainsFallbackAndProtectsOtherBindings() throws {
        let layout = try EditorSceneLayout(json: json)
        var layers = layout.layers
        var layer = layers[0]
        XCTAssertFalse(layer.scripts.allows(.brightness, on: layer))
        layer.controls.labels[.alpha] = "Opacity"
        XCTAssertFalse(layer.scripts.allows(.alpha, on: layer))
        layer.animation.tracks[.scale] = .init(field: .scale)
        XCTAssertFalse(layer.scripts.allows(.scale, on: layer))
        try layer.scripts.set(EditorSceneScripts.Field.origin.starter.code, for: .origin)
        try layer.scripts.set(EditorSceneScripts.Field.visible.starter.code, for: .visible)
        XCTAssertFalse(layer.controls.allows(.visible, on: layer))
        layers[0] = layer
        let source = EditorSceneScripts.Field.text.starter.code
        try layers[1].scripts.set(source, for: .text)
        let saved = try layout.applying(layers, to: json)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? Object)
        let raw = try XCTUnwrap(object["objects"] as? [Object])
        XCTAssertEqual((raw[0]["origin"] as? Object)?["value"] as? String, "25 10 -7")
        XCTAssertEqual((raw[0]["brightness"] as? Object)?["user"] as? String, "exposure")
        let reopened = try EditorSceneLayout(json: saved)
        XCTAssertEqual(reopened.layers[1].scripts.source(.text), source)
        var edits = reopened.layers
        try edits[1].scripts.set(nil, for: .text)
        let output = try reopened.applying(edits, to: saved)
        let parsed = try EditorSceneLayout(json: output)
        XCTAssertEqual(parsed.layers[1].text, "Hello")
        XCTAssertNil(parsed.layers[1].scripts.source(.text))
        XCTAssertNotNil(parsed.layers[0].scripts.source(.origin))
    }

    func testEditingKeepsScriptMetadataAndUnrelatedOpaqueScripts() throws {
        let source = "export function update(value) { return value; }"
        var raw: Object = ["alpha": ["value": 0.25, "script": "foreign", "scriptproperties": ["level": 1]],
                           "origin": ["value": "1 2 3", "script": "foreign syntax"]]
        var scripts = EditorSceneScripts(object: raw)
        try scripts.set(source, for: .alpha)
        let layout = try EditorSceneLayout(json: json)
        try scripts.apply(to: &raw, layer: layout.layers[0])
        XCTAssertEqual((raw["alpha"] as? Object)?["script"] as? String, source)
        XCTAssertEqual((raw["alpha"] as? Object)?["scriptproperties"] as? [String: Int], ["level": 1])
        XCTAssertEqual((raw["origin"] as? Object)?["script"] as? String, "foreign syntax")
    }

    func testScriptCountAndByteLimits() {
        let item = ["script": EditorSceneScripts.Field.identity]
        XCTAssertNoThrow(try EditorSceneScripts.validateBudget(["items": Array(repeating: item, count: 64)]))
        XCTAssertThrowsError(try EditorSceneScripts.validateBudget(["items": Array(repeating: item, count: 65)]))
        let large = ["script": String(repeating: "a", count: 16_384)]
        XCTAssertThrowsError(try EditorSceneScripts.validateBudget(["items": Array(repeating: large, count: 9)]))
    }
}

final class EditorCombinedTimelineTests: XCTestCase {
    typealias Timeline = EditorCombinedTimeline

    private let json = Data(#"""
    {"general":{"orthogonalprojection":{"width":800,"height":600}},"objects":[
       {"image":"a","alpha":1},{"text":"B"},{"image":"c","alpha":{"value":1,"animation":{
       "options":{"length":60,"events":[{"frame":4,"name":"custom"}]},"c0":[{"frame":0,"value":1}]}}}
    ]}
    """#.utf8)
    private let fade = Timeline.Row(index: 0, field: .alpha)
    private let move = Timeline.Row(index: 1, field: .origin)

    func testLinkedTimingCuesScrubAndDetachRoundTrip() throws {
        let layout = try EditorSceneLayout(json: json)
        var model = Timeline(layers: layout.layers)
        try model.join(fade)
        try model.join(move)
        try model.setKey(fade, axis: 0, at: 45, value: 0.25, cue: "Dim")
        try model.setKey(move, axis: 0, at: 45, value: 200)
        var timing = model.timing
        timing.length = 180
        timing.fps = 60
        try model.retime(timing)
        let sample = model.sampled(at: 45)
        XCTAssertEqual(sample[0].animation.tracks[.alpha]?.channels[0].first?.value, 1)
        XCTAssertEqual(sample[1].animation.tracks[.origin]?.channels[0].first?.value, 100)
        let saved = try layout.applying(model.layers, to: json)
        let reopened = try EditorSceneLayout(json: saved)
        var next = Timeline(layers: reopened.layers)
        XCTAssertEqual(next.timing, timing)
        XCTAssertEqual(next.rows, [fade, move])
        let cue = next.layers[0].animation.tracks[.alpha]?.channels[0].last
        XCTAssertEqual(cue?.frame, 90)
        XCTAssertEqual(cue?.cue, "Dim")
        XCTAssertTrue(cue?.step == true)
        next.detach(fade)
        XCTAssertEqual(next.rows, [move])
        XCTAssertEqual(next.layers[0].animation.tracks[.alpha]?.channels[0].count, 2)
        try next.setKey(move, axis: 0, at: 90, value: nil)
        XCTAssertEqual(next.layers[1].animation.tracks[.origin]?.channels[0].count, 1)
    }

    func testLockedAndCustomTracksAreNeverOverwritten() throws {
        let layout = try EditorSceneLayout(json: json)
        var model = Timeline(layers: layout.layers)
        XCTAssertThrowsError(try model.join(.init(index: 2, field: .alpha)))
        try model.join(fade)
        try model.join(move)
        var locked = Timeline(layers: model.layers, locked: [model.layers[1].id])
        var timing = locked.timing
        timing.length = 36
        XCTAssertThrowsError(try locked.retime(timing))
        XCTAssertThrowsError(try locked.setKey(move, axis: 0, at: 15, value: 8))
        XCTAssertThrowsError(try locked.setKey(fade, axis: 0, at: 15, value: 2))
        locked.detach(move)
        XCTAssertEqual(locked.layers, model.layers)
        let data = try layout.applying(model.layers, to: json)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("custom"))
    }
}
