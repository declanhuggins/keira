// SPDX-License-Identifier: MIT

import XCTest
@testable import KeiraSceneProvider

final class PreviewPointerTests: XCTestCase {
    func testPointerRequiresExplicitPreviewOptInAndNeverEnablesDesktopSampling() throws {
        var env = ["SCENE_GUI_PROJECT": "/tmp/project.json", "KEIRA_SCENE_PREVIEW_POINTER": "1"]
        XCTAssertFalse(try Launch(env).previewPointer)
        env["KEIRA_SCENE_RENDITION_PIXEL_WIDTH"] = "960"
        env["KEIRA_SCENE_RENDITION_PIXEL_HEIGHT"] = "540"
        env["KEIRA_SCENE_INTERACTION"] = "1"
        XCTAssertFalse(try Launch(env).previewPointer)
        env["KEIRA_SCENE_PREVIEW_SURFACE"] = "1"
        let launch = try Launch(env)
        XCTAssertTrue(launch.previewPointer)
        XCTAssertFalse(launch.interaction)
        env.removeValue(forKey: "KEIRA_SCENE_PREVIEW_POINTER")
        XCTAssertFalse(try Launch(env).previewPointer)
    }

    func testClickAndResetReceivedTogetherRetainBothHitPositions() throws {
        var input = PreviewPointer()
        XCTAssertNil(input.nextFrame())
        for json in [
            #"{"command":"preview-pointer-v1","phase":"down","x":0.2,"y":0.4}"#,
            #"{"command":"preview-pointer-v1","phase":"move","x":0.3,"y":0.4}"#,
            #"{"command":"preview-pointer-v1","phase":"up","x":0.4,"y":0.6}"#,
            #"{"command":"preview-pointer-v1","phase":"move","x":0.5,"y":0.5}"#
        ] {
            XCTAssertTrue(input.accept(try JSONDecoder().decode(PointerUpdate.self, from: Data(json.utf8))))
        }
        let press = try XCTUnwrap(input.nextFrame())
        XCTAssertTrue(press.down)
        XCTAssertEqual(press.position, CGPoint(x: 0.2, y: 0.4))
        let release = try XCTUnwrap(input.nextFrame())
        XCTAssertFalse(release.down)
        XCTAssertEqual(release.position, CGPoint(x: 0.4, y: 0.6))
        XCTAssertEqual(input.nextFrame()?.position, CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(input.nextFrame()?.down, false)
    }

    func testDragKeepsButtonDownAndRejectsInvalidEvents() throws {
        var input = PreviewPointer()
        XCTAssertTrue(input.accept(.init(x: 0, y: 0, phase: .down)))
        XCTAssertEqual(input.nextFrame()?.down, true)
        XCTAssertTrue(input.accept(.init(x: 0.2, y: 0.4, phase: .move)))
        let legacy = try JSONDecoder().decode(PointerUpdate.self, from: Data(#"{"x":1,"y":1}"#.utf8))
        XCTAssertTrue(input.accept(legacy))
        XCTAssertFalse(input.accept(.init(x: 1.01, y: 0, phase: .up)))
        XCTAssertFalse(input.accept(.init(x: 0, y: .nan, phase: .up)))
        let sample = try XCTUnwrap(input.nextFrame())
        XCTAssertEqual(sample.position, CGPoint(x: 1, y: 1))
        XCTAssertTrue(sample.down)
        for json in [#"{"x":0,"y":0,"phase":"other"}"#, #"{"x":true,"y":0,"phase":"up"}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(PointerUpdate.self, from: Data(json.utf8)))
        }
    }

    func testOverflowDropsCompletePairsAndRetainsReleaseForDeliveredPress() {
        var input = PreviewPointer()
        XCTAssertTrue(input.accept(.init(x: 0, y: 0, phase: .down)))
        XCTAssertEqual(input.nextFrame()?.down, true)
        XCTAssertTrue(input.accept(.init(x: 1, y: 0, phase: .up)))
        for _ in 0..<100 {
            XCTAssertTrue(input.accept(.init(x: 0.5, y: 0.5, phase: .down)))
            XCTAssertTrue(input.accept(.init(x: 0.5, y: 0.5, phase: .up)))
        }
        XCTAssertEqual(input.nextFrame()?.position, CGPoint(x: 1, y: 0))
        for _ in 0..<3 {
            XCTAssertEqual(input.nextFrame()?.down, true)
            XCTAssertEqual(input.nextFrame()?.down, false)
        }
        XCTAssertEqual(input.nextFrame()?.down, false)
    }
}
