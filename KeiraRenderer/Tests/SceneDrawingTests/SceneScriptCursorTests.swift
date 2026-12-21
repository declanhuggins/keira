// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneScriptCursorTests: XCTestCase {
    private let size = CGSize(width: 96, height: 64)
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    private func scene(_ script: String, solid: Bool = true, enabled: Bool = true,
                       saved: Bool = false) throws -> SceneComposition {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        // Both x=44 and x=50 land in the transparent strip of the child.
        // The visible half displays its script's response at x=56.
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 12))
        let white = CIImage(color: .white).cropped(to: CGRect(x: 6, y: 0, width: 10, height: 12))
        try context.writePNGRepresentation(of: white.composited(over: clear), to: dir.appendingPathComponent("tile.png"),
                                          format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let parent: Object = ["id": 1, "image": "tile.png", "origin": "48 32", "scale": "2 1 1"]
        let layer: Object = ["parent": 1, "image": "tile.png", "origin": "4 0", "size": "16 12", "solid": solid,
                             "color": ["value": "0 0 0", "script": script]]
        let general: Object = ["orthogonalprojection": ["width": 96, "height": 64]]
        let url = dir.appendingPathComponent("scene.json")
        try JSONSerialization.data(withJSONObject: ["general": general, "objects": [parent, layer]]).write(to: url)
        return try SceneComposition(archive: SceneArchive(manifestURL: url), sceneScriptEnabled: enabled,
                                    useSavedScriptValues: saved)
    }

    private func sample(_ graph: SceneComposition, _ time: Double, x: CGFloat?, y: CGFloat = 36,
                        down: Bool = false) throws -> [Int] {
        let pointer = x.map { CGPoint(x: $0 / size.width, y: 1 - y / size.height) }
        let image = try graph.frame(at: time, size: size, pointer: pointer, pointerDown: down)
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 56, y: 32, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return pixel.prefix(3).map(Int.init)
    }

    func testMovesRespectParentTransformTopLeftLocalAndWorldCoordinates() throws {
        let program = """
            export function cursorMove(e) {
                if (e.hitBox == undefined && e.worldPosition.y == input.cursorWorldPosition.y) {
                    thisLayer.color = new Vec3(e.localPosition.x / 8, e.localPosition.y / 8, e.worldPosition.x / 88);
                }
            }
            export function cursorLeave(e) { thisLayer.color = new Vec3(0, 1, 0); }
            """
        let graph = try scene(program)
        XCTAssertEqual(try sample(graph, 0, x: nil), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 1, x: 28), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 2, x: 44), [64, 64, 128])
        XCTAssertEqual(try sample(graph, 3, x: 76), [0, 255, 0])
        XCTAssertEqual(try sample(scene(program, solid: false), 0, x: 44), [0, 0, 0])
    }

    func testHoverTransitionsRepeatOnlyAfterMovementAndResetOnRewind() throws {
        let graph = try scene("""
            let enters = 0, moves = 0, leaves = 0;
            export function cursorEnter() { enters += 1; }
            export function cursorMove() { moves += 1; }
            export function cursorLeave() { leaves += 1; }
            export function update() { return new Vec3(enters / 5, moves / 5, leaves / 5); }
            """)
        XCTAssertEqual(try sample(graph, 0, x: 44), [51, 51, 0])
        XCTAssertEqual(try sample(graph, 1, x: 44), [51, 51, 0])
        XCTAssertEqual(try sample(graph, 2, x: 50), [51, 102, 0])
        XCTAssertEqual(try sample(graph, 3, x: nil), [51, 102, 51])
        XCTAssertEqual(try sample(graph, 4, x: nil), [51, 102, 51])
        XCTAssertEqual(try sample(graph, 5, x: 44), [102, 153, 51])
        XCTAssertEqual(try sample(graph, 0, x: 44), [51, 51, 0])
    }

    func testClickRequiresPressAndReleaseOnTheSameLayerAndUsesReleasePosition() throws {
        let source = """
            let count = 0;
            export function cursorClick(e) {
                count++;
                thisLayer.color = new Vec3(count / 5, e.localPosition.x / 10, 0);
            }
            """
        let graph = try scene(source, saved: true)
        XCTAssertEqual(graph.disabledScriptCount, 0)
        XCTAssertEqual(try sample(graph, 0, x: 28, down: true), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 1, x: 44, down: true), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 2, x: 44), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 3, x: 44, down: true), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 4, x: 76), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 5, x: 44, down: true), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 6, x: 50), [51, 128, 0])
        XCTAssertEqual(try sample(graph, 7, x: 50), [51, 128, 0])
        // Edges must survive a paused preview at fixed position and time.
        XCTAssertEqual(try sample(graph, 7, x: 50, down: true), [51, 128, 0])
        XCTAssertEqual(try sample(graph, 7, x: 50), [102, 128, 0])
        XCTAssertEqual(try sample(graph, 8, x: 50, down: true), [102, 128, 0])
        XCTAssertEqual(try sample(graph, 0, x: 50), [0, 0, 0])
        for blocked in [try scene(source, solid: false), try scene(source, enabled: false, saved: true)] {
            XCTAssertEqual(try sample(blocked, 0, x: 44, down: true), [0, 0, 0])
            XCTAssertEqual(try sample(blocked, 1, x: 44), [0, 0, 0])
        }
    }

    func testDisabledAndMixedButtonHandlersKeepSavedValues() throws {
        let move = "export function cursorMove() { thisLayer.color = new Vec3(1, 0, 0); }"
        XCTAssertThrowsError(try scene(move, enabled: false))
        let disabled = try scene(move, enabled: false, saved: true)
        XCTAssertEqual(disabled.disabledScriptCount, 1)
        XCTAssertEqual(try sample(disabled, 0, x: 44), [0, 0, 0])
        let mixed = try scene(move + " export function cursorWheel() {}", saved: true)
        XCTAssertEqual(mixed.disabledScriptCount, 1)
        XCTAssertEqual(try sample(mixed, 0, x: 44), [0, 0, 0])
    }

    func testButtonPollingDoesNotRequireAHitTestOrAHandler() throws {
        let graph = try scene("export function update() { return new Vec3(input.cursorLeftDown, 0, 0); }")
        XCTAssertEqual(try sample(graph, 0, x: 5), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 0, x: 5, down: true), [255, 0, 0])
        XCTAssertEqual(try sample(graph, 0, x: nil, down: true), [0, 0, 0])
    }

    func testInactiveTimerComparisonWaitsForFirstMove() throws {
        let graph = try scene("""
            let start;
            export function cursorMove() { start = engine.runtime; }
            export function update() {
                let idle = engine.runtime - start;
                if (idle >= 2) return new Vec3(1, 0, 0);
                return new Vec3(0, idle !== idle, 0);
            }
            """, saved: true)
        XCTAssertEqual(graph.disabledScriptCount, 0)
        XCTAssertEqual(try sample(graph, 3, x: 2), [0, 255, 0])
        XCTAssertEqual(try sample(graph, 4, x: 44), [0, 0, 0])
        XCTAssertEqual(try sample(graph, 6, x: 44), [255, 0, 0])
        XCTAssertEqual(try sample(graph, 0, x: 2), [0, 255, 0])
        let invalid = try scene("let start; export function update() { return engine.runtime - start; }")
        XCTAssertThrowsError(try sample(invalid, 1, x: 2))
    }

    func testDragOutsideCapturesMovesAndReleasesWithoutClick() throws {
        let graph = try scene("""
            let dragging = false, pos = 0, releases = 0, clicks = 0;
            export function cursorDown(e) { dragging = true; pos = e.worldPosition.x; }
            export function cursorMove(e) { if (dragging && input.cursorLeftDown) pos = e.worldPosition.x; }
            export function cursorUp(e) { dragging = false; releases++; }
            export function cursorClick(e) { clicks = releases; }
            export function update() { return new Vec3(pos / 88, releases / 5, clicks / 5); }
            """, saved: true)
        XCTAssertEqual(graph.disabledScriptCount, 0)
        XCTAssertEqual(try sample(graph, 0, x: 44, down: true), [128, 0, 0])
        XCTAssertEqual(try sample(graph, 1, x: 88, down: true), [255, 0, 0])
        XCTAssertEqual(try sample(graph, 2, x: 88), [255, 51, 0])
        XCTAssertEqual(try sample(graph, 3, x: 88, down: true), [255, 51, 0])
        XCTAssertEqual(try sample(graph, 4, x: 44), [255, 102, 0])
        XCTAssertEqual(try sample(graph, 5, x: 44, down: true), [128, 102, 0])
        XCTAssertEqual(try sample(graph, 5, x: 44), [128, 153, 153])
    }

    func testFailedCursorFrameCannotConsumeAnEnterEvent() throws {
        let source = """
            let count = 0;
            export function cursorEnter() { count += 1; }
            export function update() { return count * engine.timeOfDay / (engine.runtime - 1); }
            """
        let clock = SceneWallClock(zone: try XCTUnwrap(TimeZone(secondsFromGMT: 0)))
        let bindings = try Bindings([:], sceneScriptEnabled: true, clock: clock)
        let track = try bindings.inLayer(4) {
            try bindings.track(["alpha": ["value": 0, "script": source]], "alpha", .zero)
        }
        let hit = ScriptCursor(world: .zero, local: .zero, inside: true)
        func sample(_ time: Double) throws {
            let noon = Date(timeIntervalSince1970: 12 * 3600)
            try bindings.beginFrame(time: time, canvas: size, size: size, pointer: .zero, date: noon)
            XCTAssertEqual(clock.dayFraction, 0.5)
            try bindings.advanceScripts(time: time, canvas: size, size: size, pointer: .zero, spectrum: [],
                                        cursorHits: [4: hit])
        }
        XCTAssertThrowsError(try sample(1))
        XCTAssertEqual(track.at(1).x, 0)
        try sample(2)
        XCTAssertEqual(track.at(2).x, 0.5)
    }
}
