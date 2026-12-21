// SPDX-License-Identifier: MIT
import XCTest
import SceneDrawing
@testable import KeiraSceneProvider

final class MediaUpdateTests: XCTestCase {
    func testDecodesOnlyBoundedMetadataAndExplicitClear() throws {
        let packet = #"{"command":"set-media-v1","track":{"state":2,"title":"🌊","artist":"K","albumArtist":"A","albumTitle":"B","duration":20,"position":2}}"#
        XCTAssertEqual(try MediaUpdate.read(Data(packet.utf8)),
                       try SceneMediaState(playback: .paused, title: "🌊", artist: "K", albumTitle: "B",
                                           albumArtist: "A", duration: 20, position: 2))
        XCTAssertNil(try MediaUpdate.read(Data(#"{"command":"set-media-v1"}"#.utf8)))
        for (key, value) in [
            (#""state":2"#, #""state":true"#), (#""state":2"#, #""state":4"#),
            (#""state":2"#, #""state":0"#), (#""position":2"#, #""position":21"#),
            (#""position":2"#, #""position":-1"#), (#""duration":20"#, #""duration":1e28"#),
            (#""position":2"#, #""position":1.5"#),
            ("🌊", #"bad\nline"#), ("🌊", String(repeating: "a", count: 161))
        ] {
            let changed = packet.replacingOccurrences(of: key, with: value)
            XCTAssertThrowsError(try MediaUpdate.read(Data(changed.utf8)))
        }
        XCTAssertThrowsError(try MediaUpdate.read(Data((packet + String(repeating: " ", count: 512)).utf8)))
    }

    func testReadinessAdvertisesOnlySubscribedMedia() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("status-\(UUID().uuidString).json")
        let channel = try HostChannel(["KEIRA_SCENE_PROVIDER": "1", "KEIRA_SCENE_PROTOCOL_VERSION": "1",
                                       "KEIRA_SCENE_STATUS_TOKEN": UUID().uuidString, "KEIRA_SCENE_STATUS_FILE": url.path])
        for listening in [false, true, false] {
            try channel.respond(wantsMedia: listening)
            let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let features = try XCTUnwrap(receipt["capabilities"] as? [String])
            XCTAssertEqual(features.contains("host-media-v1"), listening)
            XCTAssertFalse(features.contains("host-spectrum-v1"))
        }
    }

    func testPaletteRequiresAnActiveTrackAndExactlyFiveRGBColors() throws {
        let packet = #"{"track":{"state":1,"title":"","artist":"","albumArtist":"","albumTitle":"","duration":0,"position":0,"colors":[255,0,0,0,0]}}"#
        XCTAssertNotNil(try MediaUpdate.read(Data(packet.utf8)))
        for invalid in ["[1]", "[0,0,0,0,16777216]", "[0,0,0,0,-1]", "[true,0,0,0,0]"] {
            let bad = packet.replacingOccurrences(of: "[255,0,0,0,0]", with: invalid)
            XCTAssertThrowsError(try MediaUpdate.read(Data(bad.utf8)))
        }
        let stopped = packet.replacingOccurrences(of: #""state":1"#, with: #""state":0"#)
        XCTAssertThrowsError(try MediaUpdate.read(Data(stopped.utf8)))
    }
}
