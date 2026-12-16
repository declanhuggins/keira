import XCTest
@testable import KEIRA

final class EditorSceneAudioTests: XCTestCase {
    func testLayerKeepsBindingsAndOnlyReordersExistingClips() throws {
        let files = ["sounds/a.ogg", "sounds/b.ogg", "theme.mp3"]
        var raw: [String: Any] = ["sound": files, "volume": ["value": 0.75, "user": "gain"],
                                  "startsilent": true, "metadata": "preserved"]
        var audio = EditorSceneAudio(object: raw)
        XCTAssertEqual(audio.names, ["a.ogg", "b.ogg", "theme.mp3"])
        XCTAssertEqual(audio.volume, 0.75)
        XCTAssertTrue(audio.startSilent)
        try audio.apply(to: &raw)
        XCTAssertNil(raw["playbackmode"])
        XCTAssertNil(raw["maxtime"])
        audio.firstClip = 2
        audio.volume = 0.2
        audio.mode = .single
        audio.startSilent = false
        try audio.apply(to: &raw)
        let gain = try XCTUnwrap(raw["volume"] as? [String: Any])
        XCTAssertEqual(gain["value"] as? Double, 0.2)
        XCTAssertEqual(gain["user"] as? String, "gain")
        XCTAssertEqual(raw["metadata"] as? String, "preserved")
        XCTAssertEqual(raw["sound"] as? [String], [files[2], files[0], files[1]])
        XCTAssertEqual(raw["playbackmode"] as? String, "single")
        XCTAssertEqual(raw["startsilent"] as? Bool, false)
    }

    func testSoundDelayAndGainValidation() throws {
        var raw: [String: Any] = ["sound": "sounds/rain.ogg", "mode": "random", "mintime": 1.5]
        var audio = EditorSceneAudio(object: raw)
        XCTAssertEqual(audio.mode, .random)
        XCTAssertEqual(audio.minDelay, 1.5)
        XCTAssertEqual(audio.maxDelay, 1.5)
        audio.maxDelay = 5
        try audio.apply(to: &raw)
        XCTAssertEqual(raw["maxtime"] as? Double, 5)
        audio.minDelay = 6
        XCTAssertThrowsError(try audio.apply(to: &raw))
        audio.minDelay = 0
        audio.volume = .nan
        XCTAssertThrowsError(try audio.apply(to: &raw))
        audio.volume = 1
        audio.firstClip = 3
        XCTAssertThrowsError(try audio.apply(to: &raw))
    }
}
