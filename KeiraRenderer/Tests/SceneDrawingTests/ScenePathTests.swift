// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
import XCTest
@testable import SceneDrawing

final class ScenePathTests: XCTestCase {
    private func path(_ points: [Any], closed: Bool = false) throws -> ScenePath {
        let path = try ScenePath(["path": ["points": points, "closed": closed]], bindings: Bindings([:]))
        return try XCTUnwrap(path)
    }

    func testDistanceAcrossUnequalSpansClosingEdgeAndDepth() throws {
        let open = try path(["0 0 0", "10 0 0", "10 30 0"])
        XCTAssertTrue(open.isStatic)
        let halfway = open.sample(at: 0, progress: 0.5)
        XCTAssertEqual(halfway.point.x, 10, accuracy: 0.001)
        XCTAssertEqual(halfway.point.y, 10, accuracy: 0.001)
        XCTAssertEqual(halfway.degrees, 90, accuracy: 0.001)
        XCTAssertEqual(open.sample(at: 1, progress: -10).point, .zero)
        XCTAssertEqual(open.sample(at: 1, progress: 10).point, Vector(10, 30, 0, 0))
        let closed = try path(["0 0", "3 0", "3 4"], closed: true)
        let returning = closed.sample(at: 0, progress: 9.5 / 12)
        XCTAssertEqual(returning.point.x, 1.5, accuracy: 0.001)
        XCTAssertEqual(returning.point.y, 2, accuracy: 0.001)
        XCTAssertEqual(closed.sample(at: 0, progress: 1).point, .zero)
        let depth = try path(["0 0 0", "0 0 5", "5 0 5"])
        XCTAssertEqual(depth.sample(at: 0, progress: 0.5).point, Vector(0, 0, 5, 0))
    }

    func testCubicHandleSpaceAndTangent() throws {
        let arc = try path([
            ["position": "5 10", "handleout": "0 40"],
            ["position": "45 10", "controlin": "45 50"]
        ])
        let sample = arc.sample(at: 0, progress: 0.5)
        XCTAssertEqual(sample.point.x, 25, accuracy: 0.001)
        XCTAssertEqual(sample.point.y, 40, accuracy: 0.001)
        XCTAssertEqual(sample.degrees, 0, accuracy: 0.001)
        XCTAssertEqual(arc.sample(at: 0, progress: 0).degrees, 90, accuracy: 0.001)
        XCTAssertEqual(arc.sample(at: 0, progress: 1).degrees, -90, accuracy: 0.001)
        let quarter = arc.sample(at: 0, progress: 0.25)
        XCTAssertEqual(quarter.point.y, 29.34, accuracy: 0.1)
        XCTAssertLessThan(quarter.point.x, 10)
    }

    func testAnimatedPointsRebuildOnSeekAndDegenerateCurvesAreFinite() throws {
        let animation: Object = ["frames": 10, "fps": 10, "mode": "single", "keyframes": [
            ["frame": 0, "value": "0 0 0", "interpolation": "linear"], ["frame": 10, "value": "0 40 0"]
        ]]
        let animated = try path(["10 0 0", ["position": ["value": "10 0 0", "animation": animation]]])
        XCTAssertFalse(animated.isStatic)
        for (time, expected) in [(0.0, 0.0), (1.0, 20.0), (0.5, 10.0), (0.0, 0.0)] {
            let sample = animated.sample(at: time, progress: 0.5)
            XCTAssertEqual(sample.point.x, 10, accuracy: 0.001)
            XCTAssertEqual(sample.point.y, expected, accuracy: 0.001)
            XCTAssertTrue(sample.degrees.isFinite)
        }
        let loop = try path([["position": "0 0", "handleout": "20 20"],
                             ["position": "0 0", "handlein": "-20 20"]])
        XCTAssertEqual(loop.sample(at: 0, progress: 0.5).point.y, 15, accuracy: 0.001)
        XCTAssertThrowsError(try path(["10 10"]))
        XCTAssertThrowsError(try path(["10 10", "nan 0"]))
        XCTAssertThrowsError(try path(Array(repeating: "0 0", count: 257)))
    }

    func testParentPoseOffsetAndTangentVisibleInRenderedPixels() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let size = CGSize(width: 80, height: 80)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 8))
        try context.writePNGRepresentation(of: image, to: dir.appendingPathComponent("sprite.png"),
                                          format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let path: Object = ["id": 7, "path": ["points": ["0 0", "0 40"]], "origin": "20 20 0"]
        var layer: Object = [
            "image": "sprite.png", "parent": 7, "size": "18 4", "origin": "5 2 0",
            "pathfollow": ["value": true, "user": "move"], "pathalign": true,
            "pathprogress": ["value": 0, "animation": ["fps": 30, "frames": 30, "mode": "single",
                "keyframes": [["frame": 0, "value": 0], ["frame": 30, "value": 1]]]]
        ]
        func make(_ objects: [Object], scripts: Bool = false) throws -> SceneComposition {
            let data: Object = ["general": ["orthogonalprojection": ["width": 80, "height": 80]], "objects": objects]
            let url = dir.appendingPathComponent("scene.json")
            try JSONSerialization.data(withJSONObject: data).write(to: url)
            return try SceneComposition(archive: SceneArchive(manifestURL: url), sceneScriptEnabled: scripts)
        }
        func red(_ composition: SceneComposition, time: Double, x: Int, y: Int) throws -> UInt8 {
            let frame = try composition.frame(at: time, size: size, pointer: nil)
            var bytes = [UInt8](repeating: 0, count: 4)
            context.render(frame, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return bytes[0]
        }
        let composition = try make([layer, path])
        XCTAssertFalse(composition.isStatic)
        XCTAssertEqual(try red(composition, time: 0.5, x: 25, y: 48), 255)
        XCTAssertEqual(try red(composition, time: 0.5, x: 31, y: 42), 0)
        try composition.update(properties: ["move": "false"])
        XCTAssertEqual(try red(composition, time: 0.5, x: 31, y: 22), 255)
        layer["pathprogress"] = ["value": 0, "script": "export function update() { return engine.runtime * 0.25; }"]
        XCTAssertThrowsError(try make([layer, path]))
        let scripted = try make([layer, path], scripts: true)
        XCTAssertEqual(try red(scripted, time: 3, x: 25, y: 52), 255)
        XCTAssertThrowsError(try make([layer, ["empty": true, "id": 7]], scripts: true))
    }
}
