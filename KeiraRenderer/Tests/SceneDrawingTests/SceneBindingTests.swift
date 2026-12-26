// SPDX-License-Identifier: MIT

import XCTest
@testable import SceneDrawing

final class SceneBindingTests: XCTestCase {
    private let size = CGSize(width: 100, height: 100)

    func testOptionalNullsUseDefaultsButMissingKeyframeDataFails() throws {
        let empty = NSNull()
        let object: Object = ["animation": empty, "bloomstrength": empty, "clearenabled": empty,
                              "name": empty, "objects": empty, "vector": empty, "text": empty,
                              "track": ["value": 3, "animation": empty, "script": empty, "user": empty]]
        let bindings = try Bindings([:])
        XCTAssertEqual(try bindings.scalar(object, "bloomstrength", 4), 4)
        XCTAssertEqual(try bindings.scalar(object, "clearenabled", 1), 1)
        XCTAssertEqual(try bindings.vector(object, "vector", .white), .white)
        XCTAssertEqual(try bindings.track(object, "animation", .white).at(1), .white)
        XCTAssertEqual(try bindings.track(object, "track", .zero).at(1).x, 3)
        XCTAssertEqual(try bindings.textTrack(object["text"]).value, "")
        XCTAssertEqual(try object.text("name", default: "test"), "test")
        XCTAssertTrue(try object.objects("objects", limit: 1).isEmpty)
        XCTAssertThrowsError(try components([1, empty], field: "origin", default: .zero, count: 2))
        XCTAssertThrowsError(try Track(.zero, timeline: ["keyframes": [["frame": 1, "value": empty]]],
                                       width: 1, relative: false))
        let data = try JSONSerialization.data(withJSONObject: ["disabled": empty, "samplers": [empty, "tex"]])
        let decoded = try document(data, limit: 1024)
        XCTAssertNil(decoded["disabled"])
        XCTAssertTrue((decoded["samplers"] as? [Any])?.first is NSNull)
    }

    func testDisabledScriptsRequireExplicitFallbackAndAreCountedAfterValidation() throws {
        let raw: Object = ["text": ["script": "invalid source", "value": "shown", "user": "other"],
                           "alpha": ["script": "also invalid"], "empty": ["script": NSNull(), "value": 1]]
        let data = try JSONSerialization.data(withJSONObject: raw)
        XCTAssertThrowsError(try document(data, limit: 4096))
        var count = 0
        let clean = try document(data, limit: 4096, onDisabledScript: { count += 1 })
        XCTAssertEqual(count, 2)
        XCTAssertEqual(clean["text"] as? String, "shown")
        XCTAssertNil(clean["alpha"])
        let bindings = try Bindings(["other": "hidden"])
        XCTAssertEqual(try bindings.track(clean, "alpha", .white).at(0), .white)
        XCTAssertEqual(try bindings.textTrack(clean["text"]).value, "shown")
        let enabled = try document(data, limit: 4096, sceneScriptEnabled: true, onDisabledScript: { count += 1 })
        XCTAssertThrowsError(try bindings.textTrack(enabled["text"]))
        for bad in [42, String(repeating: "x", count: 16385)] as [Any] {
            let unsafe = try JSONSerialization.data(withJSONObject: ["opacity": ["script": bad]])
            XCTAssertThrowsError(try document(unsafe, limit: 32768, onDisabledScript: { count += 1 }))
        }
        XCTAssertEqual(count, 2)
    }

    func testPreRollInterpolatesIntoTheFirstVisibleFrame() throws {
        func track(_ keys: [Object]) throws -> Track {
            try Track(.zero, timeline: ["options": ["length": 6, "fps": 1], "c0": keys], width: 1, relative: false)
        }
        let end: Object = ["frame": 2, "value": 8]
        let lead: Object = ["frame": -2, "value": 0]
        XCTAssertEqual(try track([lead, end]).at(0).x, 4, accuracy: 0.001)
        XCTAssertThrowsError(try track([["value": 0], end]))
        XCTAssertThrowsError(try track([lead, lead, end]))
        XCTAssertThrowsError(try track([lead]))
    }

    func testExportedOptionsWithIndependentChannelsAndCubicHandles() throws {
        let x: [Object] = [["frame": 0, "value": 0, "front": ["x": 1, "y": 0]],
                           ["frame": 8, "value": 8, "back": ["x": -1, "y": 0]]]
        let y = [["frame": 0, "value": 1], ["frame": 4, "value": 3]]
        let options: Object = ["fps": 2, "length": 8, "mode": "mirror"]
        let track = try Track(Vector(10, 20, 30, 0), timeline: ["options": options, "c0": x, "c1": y],
                              width: 3, relative: true)
        XCTAssertEqual(track.at(1).x, 10.84714, accuracy: 0.0001)
        XCTAssertEqual(track.at(1).y, 22)
        XCTAssertEqual(track.at(1).z, 30)
        XCTAssertEqual(track.at(4), Vector(18, 23, 30, 0))
        XCTAssertEqual(track.at(7), track.at(1))
        for bad in [[["frame": -1, "value": 1]], [x[0], x[0]], [["frame": 1, "value": NSNull()]],
                    [["frame": 1, "value": 1, "front": ["x": 2.1]]]] as [[Object]] {
            XCTAssertThrowsError(try Track(.zero, timeline: ["options": options, "c0": bad],
                                           width: 1, relative: false))
        }
    }

    func testExportedLayerTransformsRequireThreeChannelsAndUseRelativePresence() throws {
        let bindings = try Bindings([:])
        for key in ["origin", "scale", "angles"] {
            var animation: Object = ["options": ["fps": 60, "length": 60],
                                     "c0": [["frame": 0, "value": 25]], "c1": []]
            func sample() throws -> Vector {
                let layer: Object = [key: ["value": "10 20 30", "animation": animation]]
                return try bindings.track(layer, key, .zero, count: 3, relative: true).at(0)
            }
            XCTAssertEqual(try sample().x, 10)
            animation["c2"] = []
            XCTAssertEqual(try sample().x, 25)
            XCTAssertEqual(try sample().y, 0)
            animation["relative"] = false
            XCTAssertEqual(try sample().x, 35)
        }
    }

    func testSingleHandleAndCrossedHandlesFollowSceneTime() throws {
        let options: Object = ["fps": 2, "length": 8, "mode": "single"]
        func sample(_ front: Object, _ back: Object, at time: Double) throws -> Double {
            let keys: [Object] = [["frame": 0, "value": 0, "front": front],
                                  ["frame": 8, "value": 8, "back": back]]
            return try Track(.zero, timeline: ["options": options, "c0": keys],
                             width: 1, relative: false).at(time).x
        }
        XCTAssertEqual(try sample(["x": 1], ["enabled": false, "x": -1], at: 2), 2.22453, accuracy: 0.0001)
        XCTAssertEqual(try sample([:], ["x": -1], at: 2), 5.77547, accuracy: 0.0001)
        XCTAssertEqual(try sample(["x": 2], ["x": -2], at: 1), 0.237797, accuracy: 0.0001)
    }

    func testStepUsesFinalAuthoredFrameOfIncomingSegment() throws {
        let options: Object = ["fps": 10, "length": 10, "mode": "single"]
        let keys: [Object] = [["frame": 0, "value": 0, "front": ["x": 1]],
                              ["frame": 5, "value": 10, "step": true],
                              ["frame": 10, "value": 20]]
        let track = try Track(.zero, timeline: ["options": options, "c0": keys], width: 1, relative: false)
        XCTAssertEqual(track.at(0.4).x, 0)
        XCTAssertEqual(track.at(0.45).x, 5)
        XCTAssertEqual(track.at(0.5).x, 10)
        XCTAssertEqual(track.at(0.75).x, 15)
    }

    func testExportedWrapAndTimelineInputToScript() throws {
        let keys = [["frame": 1, "value": 1], ["frame": 3, "value": 3]]
        let options: Object = ["fps": 1, "length": 4, "wraploop": true]
        let timeline: Object = ["options": options, "c0": keys]
        let track = try Track(.zero, timeline: timeline, width: 1, relative: false)
        XCTAssertEqual(track.at(0).x, 2)
        XCTAssertEqual(track.at(7.5).x, 2.5)
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let binding: Object = ["animation": timeline, "script": "export function update(x) { return x + 10; }"]
        let animated = try bindings.track(["alpha": binding], "alpha", .zero)
        for t in [1.0, 2.0, 3.0, 0.0] {
            try bindings.beginFrame(time: t, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(animated.at(t).x, track.at(t).x + 10)
        }
    }

    func testClockTextUsesOneLocalInstantAndAuthoredFallback() throws {
        let source = """
            export let marker = 'Day ';
            const weekdays = ['Su','Mo','Tu','We','Th','Fr','Sa'];
            export function update() {
                const when = new Date();
                const minute = ('0' + when.getMinutes()).slice(-2);
                return marker + weekdays[when.getDay()] + ' ' + when.getFullYear() + '/' +
                  (when.getMonth() + 1) + '/' + when.getDate() + ' ' + when.getHours() + ':' + minute;
            }
            """
        let clock = SceneWallClock(zone: try XCTUnwrap(TimeZone(secondsFromGMT: 3600)))
        let bindings = try Bindings([:], sceneScriptEnabled: true, clock: clock)
        let text = try bindings.textTrack(["script": source, "value": "before"])
        XCTAssertEqual(text.initial, "before")
        XCTAssertEqual(text.value, "before")
        XCTAssertFalse(text.isConstant)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil, date: Date(timeIntervalSince1970: 120))
        XCTAssertEqual(text.value, "Day Th 1970/1/1 1:02")
        XCTAssertTrue(try bindings.textTrack("fixed").isConstant)
    }

    func testOversizeScriptTextRollsBack() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let original = String(repeating: "a", count: 2049)
        let text = try bindings.textTrack(["script": "export function update(t) { return t + t; }", "value": original])
        XCTAssertThrowsError(try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil))
        XCTAssertEqual(text.value, original)
    }

    func testSharedPropertyScopeRollbackAndRewind() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let source = """
            let one = 1, step = 1;
            export function update() {
                let count = shared.counter || 0, result = count + one;
                { const one = 5; shared.counter = count + step; }
                return result;
            }
            """
        let a = try bindings.track(["x": ["script": source]], "x", .zero)
        let b = try bindings.textTrack(["script": "export function update() { return 'Step ' + shared.counter; }"])
        let fail = "export function update() { if (engine.runtime == 1) return 0 / 0; return 0; }"
        _ = try bindings.track(["x": ["script": fail]], "x", .zero)
        func advance(_ t: Double) throws {
            try bindings.beginFrame(time: t, canvas: size, size: size, pointer: nil)
        }
        try advance(0)
        XCTAssertEqual(a.at(0).x, 1)
        XCTAssertEqual(b.value, "Step 1")
        XCTAssertThrowsError(try advance(1))
        XCTAssertEqual(b.value, "Step 1")
        try advance(2)
        XCTAssertEqual(a.at(2).x, 2)
        XCTAssertEqual(b.value, "Step 2")
        try advance(0)
        XCTAssertEqual(b.value, "Step 1")
    }

    func testSharedValuesAndNestedBlocksStayBounded() throws {
        let shared = ScriptShared(nil)
        for n in 0..<128 { try shared.set(String(n), .number(Double(n))) }
        try shared.set("0", .text("again"))
        XCTAssertThrowsError(try shared.set("extra", .number(1)))
        XCTAssertThrowsError(try shared.set("1", .namespace(.engine)))
        XCTAssertThrowsError(try shared.set("2", .audio(32)))
        let deep = String(repeating: "{", count: 30) + String(repeating: "}", count: 30)
        XCTAssertThrowsError(try SceneScriptProgram("export function update() " + deep))
    }

    func testNestedUserControlUsesOutermostAvailableOverride() throws {
        let source = """
            export let scriptProperties = createScriptProperties()
                .addCheckbox({name: 'flag', value: true}).finish();
            export function update() { return scriptProperties.flag ? 'on' : 'off'; }
            """
        var raw: Object = ["user": "first", "value": ["user": "second", "value": false]]
        func text(_ props: [String: String]) throws -> String {
            let bindings = try Bindings(props, sceneScriptEnabled: true)
            let label = try bindings.textTrack(["script": source, "scriptproperties": ["flag": raw]])
            try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
            return label.value
        }
        XCTAssertEqual(try text([:]), "off")
        XCTAssertEqual(try text(["second": "true"]), "on")
        XCTAssertEqual(try text(["first": "false", "second": "true"]), "off")
        for _ in 0..<8 { raw = ["value": raw] }
        XCTAssertThrowsError(try text([:]))
    }
}
