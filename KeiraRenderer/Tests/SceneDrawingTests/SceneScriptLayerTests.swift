// SPDX-License-Identifier: MIT

import CoreGraphics
import XCTest
@testable import SceneDrawing

final class SceneScriptLayerTests: XCTestCase {
    private let size = CGSize(width: 320, height: 240)

    private func makeLayer(_ name: String, id: String, parent: Int? = nil,
                           scale: Track = Track(.white)) -> ScriptLayer {
        ScriptLayer(name: name, parent: parent, origin: Track(Vector(7, 8, 9, 0)),
                    scale: scale, angles: Track(Vector(0, 0, .pi / 2, 0)), size: size,
                    visible: Track(.white), alpha: Track(.white), color: Track(.white),
                    id: id, angleScale: 180 / .pi)
    }

    private func fixture(_ script: String, frameEnds: [Double] = []) throws -> (Bindings, Track) {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let track = try bindings.inLayer(2) {
            try bindings.track(["scale": ["value": 1, "script": script]], "scale", .white, count: 3)
        }
        var owner = makeLayer("42", id: "76", parent: 1, scale: track)
        owner.frameEnds = frameEnds
        bindings.setScriptLayers([
            makeLayer("Container", id: "42", scale: Track(Vector(-2, 3, 1, 0))),
            makeLayer("Outline", id: "59", parent: 0),
            owner
        ])
        return (bindings, track)
    }

    func testRotationUpdateReadsAndWritesDegreesOnRadianLayer() throws {
        let bindings = try Bindings([:], sceneScriptEnabled: true)
        let script = "export function update(value) { value.y = value.z + 40; return value; }"
        let track = try bindings.inLayer(0) {
            try bindings.track(["angles": ["value": "0 0 1.570796327", "script": script]], "angles", .zero, count: 3)
        }
        bindings.setScriptLayers([ScriptLayer(name: "Panel", parent: nil, origin: nil, scale: Track(.white),
            angles: track, size: size, visible: Track(.white), alpha: Track(.white), color: Track(.white),
            angleScale: 180 / .pi)])
        for time in [0.0, 0.25] {
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(track.at(time).y, 130 * .pi / 180, accuracy: 0.00001)
            XCTAssertEqual(track.at(time).z, .pi / 2, accuracy: 0.00001)
        }
    }

    func testClockCanSelectAnAtlasFrameWithoutChangingVisibility() throws {
        let (bindings, track) = try fixture("""
            export function update(value) {
                const clock = new Date();
                thisLayer.getTextureAnimation().setFrame(clock.getHours() >= 12 ? 1 : 0);
                return value;
            }
            """, frameEnds: [0.125, 0.25])
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_715_000_000))
        for (time, hour, expected) in [(0.0, 8, 0), (1.0, 17, 1), (2.0, 8, 0)] {
            let date = try XCTUnwrap(Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day))
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil, date: date)
            XCTAssertEqual(bindings.scriptFrame(for: 2), expected)
            XCTAssertNil(bindings.scriptFrame(for: 0))
            XCTAssertEqual(track.at(time).x, 1)
        }
    }

    func testPrivateAtlasClockUsesFrameDurationsAndCanRejoinGlobalPlayback() throws {
        let (bindings, track) = try fixture("""
            let animation;
            export function init() {
                animation = thisLayer.getTextureAnimation();
                thisLayer.getTextureAnimation().rate = 2;
                animation.stop();
                animation.setFrame(1);
            }
            export function update() {
                if (engine.runtime == 1) animation.play();
                if (engine.runtime == 2) animation.pause();
                if (engine.runtime == 3) animation.join();
                return new Vec3(animation.getFrame(), animation.frameCount, animation.isPlaying() ? 1 : 0);
            }
            """, frameEnds: [0.25, 0.75, 1.0])
        for (time, index, playing) in [(0.0, 1, false), (0.5, 1, false), (1, 1, true), (1.25, 2, true),
                                        (1.375, 0, true), (2, 1, false), (2.5, 1, false), (3, 0, true), (0, 1, false)] {
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: nil)
            XCTAssertEqual(track.at(time).x, Double(index))
            XCTAssertEqual(track.at(time).y, 3)
            XCTAssertEqual(track.at(time).z, playing ? 1 : 0)
            XCTAssertEqual(bindings.scriptFrame(for: 2), time == 3 ? nil : index)
        }
    }

    func testInvalidAtlasFrameDoesNotPublishOtherChanges() throws {
        let (bindings, _) = try fixture("""
            export function update(value) {
                const animation = thisLayer.getTextureAnimation();
                animation.stop();
                animation.setFrame(engine.runtime == 0 ? 1 : 2);
                return value;
            }
            """, frameEnds: [0.1, 0.2])
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertThrowsError(try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil))
        XCTAssertEqual(bindings.scriptFrame(for: 2), 1)
    }

    func testParentChainsLocalValuesAndLayerNamePrecedence() throws {
        let (bindings, track) = try fixture("""
            let root;
            export function init() { root = thisLayer.getParent().getParent(); }
            export function update(value) {
                if (thisScene.getLayer(1) !== thisLayer.getParent() || thisScene.getLayer('42') !== thisLayer ||
                    thisScene.getLayerByID('42') !== root || thisScene.getLayer('59').name !== 'Outline' ||
                    thisScene.getLayer('Container') !== root || root.getParent() || thisScene.getLayer(3) ||
                    thisScene.getLayer(-1) || thisScene.getLayer('missing')) return value;
                thisLayer.horizontalalign = root.scale.x < 0 ? 'left' : 'right';
                thisLayer.verticalalign = 'top';
                return new Vec3(root.size.x / Math.abs(root.scale.x), root.origin.y + thisScene.getLayerCount(),
                                root.angles.z);
            }
            """)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(track.at(0).x, 160)
        XCTAssertEqual(track.at(0).y, 11)
        XCTAssertEqual(track.at(0).z, 90, accuracy: 1e-9)
        XCTAssertEqual(bindings.scriptAlignment(for: 2, field: "horizontalalign"), "left")
        XCTAssertEqual(bindings.scriptAlignment(for: 2, field: "verticalalign"), "top")
        XCTAssertNil(bindings.scriptAlignment(for: 1, field: "horizontalalign"))
    }

    func testLayerReferencesCannotEscapeOrWriteAnotherLayer() throws {
        for statement in ["let p = thisLayer.getParent(); p.visible = false;",
                          "shared.object = thisScene.getLayer(0);", "return thisScene.getLayer(99).scale;"] {
            let (bindings, _) = try fixture("export function update(value) { \(statement) }")
            XCTAssertThrowsError(try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil))
        }
    }

    func testGraphReselectionRebindsReferencesWithoutChangingThePreviousGraph() throws {
        let source = """
            let root;
            export function init() { root = thisScene.getLayer("Container"); }
            export function update() { return root.scale; }
            """
        let (previous, original) = try fixture(source)
        try previous.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(original.at(0).x, -2)
        let next = try Bindings(["selection": "2"], sceneScriptEnabled: true, previous: previous)
        let output = try next.inLayer(2) {
            try next.track(["scale": ["value": 1, "script": source]], "scale", .white, count: 3)
        }
        next.setScriptLayers([
            makeLayer("Outline", id: "59", parent: 1),
            makeLayer("Container", id: "42", scale: Track(Vector(9, 3, 1, 0))),
            makeLayer("42", id: "76", parent: 0, scale: output)
        ])
        try next.beginFrame(time: 1, canvas: size, size: size, pointer: nil)
        XCTAssertEqual(output.at(1).x, 9)
        XCTAssertEqual(original.at(1).x, -2)
    }

    func testFailedFrameRollsBackAlignmentAlongWithProperty() throws {
        let (bindings, track) = try fixture("""
            export function update(value) {
                thisLayer.horizontalalign = engine.runtime > 0 ? 'right' : 'left';
                if (engine.runtime > 0) return 1 / 0;
                return new Vec3(2);
            }
            """)
        try bindings.beginFrame(time: 0, canvas: size, size: size, pointer: nil)
        XCTAssertThrowsError(try bindings.beginFrame(time: 1, canvas: size, size: size, pointer: nil))
        XCTAssertEqual(bindings.scriptAlignment(for: 2, field: "horizontalalign"), "left")
        XCTAssertEqual(track.at(1).x, 2)
    }
}
