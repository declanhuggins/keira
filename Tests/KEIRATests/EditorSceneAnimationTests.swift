import XCTest
@testable import KEIRA

final class EditorSceneAnimationTests: XCTestCase {
    typealias Object = [String: Any]

    func testNewTracksRoundTripUsingCompleteExportedChannels() throws {
        let json = Data(#"""
        {"general":{"orthogonalprojection":{"width":640,"height":360}},"objects":[
            {"id":7,"image":"models/photo.json","origin":"210 95 -8","alpha":0.8}
        ]}
        """#.utf8)
        let layout = try EditorSceneLayout(json: json)
        var layer = layout.layers[0]
        for field in EditorSceneAnimation.Field.allCases {
            var track = EditorSceneAnimation.Track(field: field, opacity: 0.8)
            track.channels[field == .angles ? 2 : 0].append(.init(frame: 45, value: field == .alpha ? 0.1 : 1))
            layer.animation.tracks[field] = track
        }
        layer.origin = CGPoint(x: 100, y: 35)
        let result = try layout.applying([layer], to: json)
        let reopened = try EditorSceneLayout(json: result)
        let tracks = reopened.layers[0].animation.tracks
        XCTAssertEqual(reopened.layers[0].origin, layer.origin)
        XCTAssertEqual(tracks.count, 4)
        XCTAssertEqual(tracks[.origin]?.relative, true)
        XCTAssertEqual(tracks[.scale]?.channels.map(\.count), [2, 1, 1])
        XCTAssertEqual(tracks[.angles]?.channels[2].last?.value, 1)
        XCTAssertEqual(tracks[.alpha]?.relative, false)
        XCTAssertEqual(tracks[.alpha]?.channels[0].map(\.value), [0.8, 0.1])
        XCTAssertEqual(tracks[.origin]?.mode, "mirror")
    }

    func testMovesChannelKeyWithoutLosingHandlesMetadataOrPropertyBinding() throws {
        let json = Data(#"""
        {"origin":{"user":"position","value":"5 7 9","animation":{
            "options":{"fps":24,"length":60,"mode":"loop","name":"rise","wraploop":true},
            "relative":false,
            "c0":[{"frame":0,"value":0},{"frame":15,"value":3,"back":{"x":-1,"y":1}},{"frame":30,"value":7}],
            "c1":[{"frame":12,"value":4,"step":true}],"c2":[]}}}
        """#.utf8)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Object)
        var anim = EditorSceneAnimation(object: object)
        var track = try XCTUnwrap(anim.tracks[.origin])
        XCTAssertTrue(track.relative)
        var key = track.channels[0].remove(at: 1)
        key.frame = 45
        key.value = 12
        track.channels[0].append(key)
        anim.tracks[.origin] = track
        try anim.apply(to: &object)
        let origin = try XCTUnwrap(object["origin"] as? Object)
        let raw = try XCTUnwrap(origin["animation"] as? Object)
        XCTAssertEqual(origin["user"] as? String, "position")
        XCTAssertEqual(raw["relative"] as? Bool, false)
        XCTAssertEqual((raw["options"] as? Object)?["name"] as? String, "rise")
        XCTAssertEqual((raw["options"] as? Object)?["wraploop"] as? Bool, true)
        let x = try XCTUnwrap(raw["c0"] as? [Object])
        XCTAssertEqual(x.last?["frame"] as? Double, 45)
        XCTAssertEqual(x.last?["value"] as? Double, 12)
        XCTAssertEqual((x.last?["back"] as? Object)?["x"] as? Int, -1)
        XCTAssertEqual((raw["c1"] as? [Object])?.first?["step"] as? Bool, true)
        anim.tracks[.origin] = nil
        try anim.apply(to: &object)
        XCTAssertNil((object["origin"] as? Object)?["animation"])
        XCTAssertEqual((object["origin"] as? Object)?["value"] as? String, "5 7 9")
    }

    func testSmoothUsesBothTangentsAndHoldUsesDestinationOnly() throws {
        var object: Object = ["alpha": 1]
        var animation = EditorSceneAnimation(object: object)
        var track = EditorSceneAnimation.Track(field: .alpha)
        track.channels[0].append(.init(frame: 45, value: 0))
        track.channels[0].append(.init(frame: 90, value: 1))
        track.setCurve(.smooth, axis: 0, key: 1)
        track.setCurve(.hold, axis: 0, key: 2)
        animation.tracks[.alpha] = track
        try animation.apply(to: &object)
        let data = try JSONSerialization.data(withJSONObject: object)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        let reopened = EditorSceneAnimation(object: raw)
        let opacity = try XCTUnwrap(reopened.tracks[.alpha])
        XCTAssertEqual(opacity.curve(axis: 0, key: 1), .smooth)
        XCTAssertEqual(opacity.curve(axis: 0, key: 2), .hold)
        XCTAssertFalse(opacity.channels[0][1].step)
        XCTAssertTrue(opacity.channels[0][2].step)
    }

    func testPreviewSamplesIndependentAxesWithoutChangingAuthoredKeys() throws {
        var animation = EditorSceneAnimation(object: [:])
        var track = EditorSceneAnimation.Track(field: .origin)
        track.channels[0].append(.init(frame: 40, value: 80))
        track.channels[1].append(.init(frame: 20, value: 6))
        track.setCurve(.smooth, axis: 0, key: 1)
        track.setCurve(.hold, axis: 1, key: 1)
        animation.tracks[.origin] = track
        animation.tracks[.alpha] = .init(field: .alpha)
        let preview = try XCTUnwrap(animation.preview(.origin, at: 10))
        let pose = try XCTUnwrap(preview.tracks[.origin])
        XCTAssertEqual(pose.channels.map(\.count), [1, 1, 1])
        XCTAssertEqual(pose.channels[0][0].value, 12.5, accuracy: 0.00001)
        XCTAssertEqual(pose.channels[1][0].value, 0)
        XCTAssertEqual(animation.preview(.origin, at: 20)?.tracks[.origin]?.channels[1][0].value, 6)
        XCTAssertEqual(preview.tracks[.alpha], animation.tracks[.alpha])
        XCTAssertEqual(animation.tracks[.origin], track)
    }

    func testPreviewWrapAndHoldEdges() throws {
        var track = EditorSceneAnimation.Track(field: .alpha)
        let keys = [EditorSceneAnimation.Key(frame: 10, value: 0), .init(frame: 80, value: 1)]
        track.mode = "loop"
        XCTAssertEqual(track.sample(keys, frame: 0), 0)
        XCTAssertEqual(track.sample(keys, frame: 90), 1)
        XCTAssertEqual(track.sample(keys, frame: 45), 0.5)
        track.wrapLoop = true
        XCTAssertEqual(track.sample(keys, frame: 0), 0.5)
        XCTAssertEqual(track.sample(keys, frame: 90), 0.5)
        XCTAssertNil(track.sample([], frame: 0))
    }

    func testUnsupportedTimelineAndScriptSurviveAnotherEditAndInvalidKeysAreRejected() throws {
        var object: Object = ["origin": ["value": "0 0 0", "animation": "opaque"],
                              "angles": ["value": "0 0 0", "script": "protected"]]
        var anim = EditorSceneAnimation(object: object)
        XCTAssertEqual(anim.protected, [.origin, .angles])
        var track = EditorSceneAnimation.Track(field: .alpha)
        anim.tracks[.alpha] = track
        try anim.apply(to: &object)
        XCTAssertEqual((object["origin"] as? Object)?["animation"] as? String, "opaque")
        XCTAssertEqual((object["angles"] as? Object)?["script"] as? String, "protected")
        for frame in [-1.0, 0.0, 91.0, .infinity] {
            track.channels[0] = [.init(frame: 0, value: 1), .init(frame: frame, value: 0)]
            anim.tracks[.alpha] = track
            XCTAssertThrowsError(try anim.apply(to: &object))
        }
        track.channels[0] = Array(repeating: .init(frame: 0, value: 1), count: 4097)
        XCTAssertFalse(track.valid(.alpha))
    }
}
