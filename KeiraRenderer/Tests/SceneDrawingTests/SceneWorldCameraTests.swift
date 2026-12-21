// SPDX-License-Identifier: MIT

import CoreImage
import Metal
import SceneInput
import XCTest
@testable import SceneDrawing

final class SceneWorldCameraTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private let view: Object = ["eye": "0 0 4", "center": "0 0 0", "up": "0 1 0"]
    private let options: Object = ["fov": 90, "nearz": 0.1, "farz": 12]
    private var directory: URL!

    override func setUpWithError() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        v -1 -1 0
        v 1 -1 0
        v 1 1 0
        v -1 1 0
        f 1 2 3 4
        """.write(to: directory.appendingPathComponent("sheet.obj"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func write(_ data: Object, file: String) throws {
        try JSONSerialization.data(withJSONObject: data).write(to: directory.appendingPathComponent(file))
    }

    private func scene(_ objects: [Object], camera: Object = [:], general: Object = [:]) throws -> SceneComposition {
        let data: Object = ["objects": objects, "camera": view.merging(camera) { _, new in new },
                            "general": options.merging(general) { _, new in new }]
        try write(data, file: "scene.json")
        return try SceneComposition(archive: SceneArchive(manifestURL: directory.appendingPathComponent("scene.json")))
    }

    private func sheet(_ color: String, at origin: String, scale: Double = 1) -> Object {
        ["model": "sheet.obj", "color": color, "origin": origin, "scale": [scale, scale, scale], "lighting": false]
    }

    private func pixel(_ scene: SceneComposition, _ x: Int, _ y: Int, time: Double = 0,
                       side: Int = 80) throws -> [UInt8] {
        let frame = try scene.frame(at: time, size: CGSize(width: side, height: side), pointer: nil)
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(frame, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return bytes
    }

    func testPerspectiveDepthClippingAndOcclusionDoNotDependOnDrawOrder() throws {
        try requireMeshOutput()
        let red = sheet("1 0 0", at: "0 0 2", scale: 0.25)
        let blue = sheet("0 0 1", at: "0 0 0")
        for order in [[red, blue], [blue, red]] {
            let composition = try scene(order + [sheet("0 1 0", at: "0 0 3.95"), sheet("0 1 0", at: "0 0 5"),
                                                 sheet("0 1 0", at: "0 0 -9", scale: 20)])
            XCTAssertTrue(composition.isStatic)
            XCTAssertEqual(try pixel(composition, 40, 40), [255, 0, 0, 255])
            XCTAssertEqual(try pixel(composition, 48, 40), [0, 0, 255, 255])
            XCTAssertEqual(try pixel(composition, 52, 40), [0, 0, 0, 255])
        }
    }

    func testOffAxisCameraAndPointLightShareWorldUnitsAtDifferentResolutions() throws {
        try requireMeshOutput()
        var surface = sheet("1 1 1", at: "0 1 -1", scale: 0.5)
        surface["angles"] = "0 1.57079633 0"
        surface["lighting"] = true
        let light: Object = ["light": "point", "origin": "2 1 -1", "radius": 4, "color": "1 0 0"]
        let composition = try scene([surface, light], camera: ["eye": "4 0 0"], general: ["ambientcolor": "0 0 0"])
        let red = try pixel(composition, 50, 50)
        XCTAssertGreaterThan(red[0], 40)
        XCTAssertLessThan(red[0], 100)
        XCTAssertEqual(red[1], 0)
        XCTAssertEqual(try pixel(composition, 30, 30), [0, 0, 0, 255])
        XCTAssertEqual(Double(try pixel(composition, 100, 100, side: 160)[0]), Double(red[0]), accuracy: 3)
    }

    private func key(_ x: Int, _ time: Double) -> Object {
        ["timestamp": time, "eye": "\(x) 0 4", "center": "\(x) 0 0", "up": "0 1 0"]
    }

    func testShotInterpolationCutLoopAndSeeking() throws {
        try requireMeshOutput()
        let shots: [Object] = [["duration": 2, "transforms": [key(0, 0), key(2, 2)]],
                               ["duration": 2, "transforms": [key(-1, 0), key(-2, 2)]]]
        try write(["paths": shots], file: "shots.json")
        let composition = try scene([sheet("1 0 0", at: "0 0 0", scale: 0.4)], camera: ["paths": ["shots.json"]])
        XCTAssertFalse(composition.isStatic)
        for (time, x) in [(0.0, 40), (1, 30), (2, 50), (4, 40), (1, 30)] {
            XCTAssertEqual(try pixel(composition, x, 40, time: time), [255, 0, 0, 255])
            XCTAssertEqual(try pixel(composition, x + 6, 40, time: time), [0, 0, 0, 255])
        }
    }

    func testDefaultVerticalFieldAndTwoKeySplineAtQuarterTimes() throws {
        try write(["objects": []], file: "scene.json")
        let source = try SceneArchive(manifestURL: directory.appendingPathComponent("scene.json"))
        try write(["paths": [["duration": 4, "transforms": [key(0, 0), key(8, 4)]]]], file: "shots.json")
        let camera = try SceneWorldCamera(camera: ["paths": ["shots.json"]], general: [:],
                                          bindings: Bindings([:]), resources: SceneResources(source))
        let start = try camera.view(at: 0, aspect: 2)
        XCTAssertEqual(start.clip.columns.1.y, -1 / tan(Float.pi * 25 / 180), accuracy: 0.0001)
        XCTAssertEqual(start.clip.columns.0.x, -start.clip.columns.1.y / 2, accuracy: 0.0001)
        for (time, x) in [(0.0, 0.0), (1, 1.625), (2, 4), (3, 6.375), (4, 0), (9, 1.625)] {
            let sample = try camera.view(at: time, aspect: 2)
            XCTAssertEqual(sample.eye.x, Float(x), accuracy: 0.0001)
        }
    }

    func testOneKeyShotHoldsAcrossLoops() throws {
        try requireMeshOutput()
        try write(["paths": [["duration": 5, "transforms": [key(1, 0)]]]], file: "shots.json")
        let composition = try scene([sheet("1 0 0", at: "0 0 0", scale: 0.4)], camera: ["paths": ["shots.json"]])
        XCTAssertTrue(composition.isStatic)
        for time in [0.0, 4.99, 10, 1] {
            XCTAssertEqual(try pixel(composition, 30, 40, time: time), [255, 0, 0, 255])
            XCTAssertEqual(try pixel(composition, 40, 40, time: time), [0, 0, 0, 255])
        }
    }

    func testExplicitOrthographicCanvasIgnoresEditorCamera() throws {
        try requireMeshOutput()
        let composition = try scene([sheet("0 0 1", at: "40 40 0", scale: 4)],
                                    camera: ["eye": "0 0 0"], general: ["orthogonalprojection": ["width": 80, "height": 80]])
        XCTAssertEqual(composition.canvasSize, CGSize(width: 80, height: 80))
        XCTAssertEqual(try pixel(composition, 40, 40), [0, 0, 255, 255])
    }

    func testRejectsDegenerateCameraAndInvalidPathMetadata() throws {
        let surface = sheet("1 1 1", at: "0 0 0")
        for invalid: Object in [["up": "0 0 1"], ["eye": "0 0 0"], ["paths": ["../outside.json"]]] {
            XCTAssertThrowsError(try scene([surface], camera: invalid))
        }
        for invalid: Object in [["nearz": -1], ["nearz": 14], ["fov": 180]] {
            XCTAssertThrowsError(try scene([surface], general: invalid))
        }
        for frames in [[], [key(1, 1)], [key(1, 0), key(2, 0)], [key(0, 0), key(1, 3)],
                       Array(repeating: key(1, 0), count: 513)] {
            try write(["paths": [["duration": 2, "transforms": frames]]], file: "shots.json")
            XCTAssertThrowsError(try scene([surface], camera: ["paths": ["shots.json"]]))
        }
    }
}
