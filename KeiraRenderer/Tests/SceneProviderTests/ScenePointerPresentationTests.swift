// SPDX-License-Identifier: MIT

import CoreImage
import XCTest
@testable import KeiraSceneProvider

final class ScenePointerPresentationTests: XCTestCase {
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    private func project(requireRawPosition: Bool = false) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let project = folder.appendingPathComponent("project.json")
        try Data(#"{"type":"scene","file":"scene.json"}"#.utf8).write(to: project)
        let script = """
            export function cursorClick(e) {
                \(requireRawPosition ? "if (input.cursorScreenPosition.x != 162.5 || input.cursorScreenPosition.y != 37.5) return;" : "")
                thisLayer.color = new Vec3(1, e.localPosition.x / 6, e.worldPosition.y / 65);
            }
            """
        let layer: [String: Any] = ["image": "tile.png", "origin": "25 65", "size": "12 12",
                                    "color": ["value": "0 0 0", "script": script]]
        let scene: [String: Any] = ["objects": [layer], "general": ["orthogonalprojection": ["width": 100, "height": 100]]]
        try JSONSerialization.data(withJSONObject: scene).write(to: folder.appendingPathComponent("scene.json"))
        let image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 12, height: 12))
        try context.writePNGRepresentation(of: image, to: folder.appendingPathComponent("tile.png"),
                                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return project
    }

    // Screen points use the top-left origin of the provider's input stream.
    private func click(_ launch: Launch, bounds: CGRect, at point: CGPoint, probe: CGPoint) throws -> [UInt8] {
        let frames = try SceneFrames(config: launch)
        let pointer = CGPoint(x: point.x / bounds.width, y: point.y / bounds.height)
        _ = try frames.frame(at: 0, bounds: bounds, scale: 0.5, pointer: pointer, spectrum: [],
                             pointerDown: true, consumingQueue: nil)
        let release = try frames.frame(at: 0.1, bounds: bounds, scale: 0.5, pointer: pointer, spectrum: [],
                                       pointerDown: false, consumingQueue: nil)
        let rendered = try frames.image(for: release, bounds: bounds)
        var pixel = [UInt8](repeating: 0, count: 4)
        let rect = CGRect(x: floor(probe.x), y: floor(bounds.height - probe.y), width: 1, height: 1)
        context.render(rendered, toBitmap: &pixel, rowBytes: 4, bounds: rect, format: .RGBA8, colorSpace: nil)
        return Array(pixel.prefix(3))
    }

    func testClickFollowsRenderedTileUnderFitZoomPanAndFlip() throws {
        var launch = try Launch(["SCENE_GUI_PROJECT": project().path, "SCENE_JS_RUNTIME": "1"])
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 100)
        launch.scaling = 1
        let tile = CGPoint(x: 75, y: 35)
        XCTAssertEqual(try click(launch, bounds: bounds, at: CGPoint(x: 50, y: 35), probe: tile), [0, 0, 0])
        XCTAssertEqual(try click(launch, bounds: bounds, at: tile, probe: tile), [255, 255, 255])
        launch.flip = true
        launch.pan = CGPoint(x: 0.125, y: -0.1)
        launch.zoom = 1.5
        let transformed = CGPoint(x: 162.5, y: 37.5)
        XCTAssertEqual(try click(launch, bounds: bounds, at: tile, probe: transformed), [0, 0, 0])
        XCTAssertEqual(try click(launch, bounds: bounds, at: transformed, probe: transformed), [255, 255, 255])
        launch.project = try project(requireRawPosition: true)
        XCTAssertEqual(try click(launch, bounds: bounds, at: transformed, probe: transformed), [255, 255, 255])
    }

    func testVerticalFitBarsAndFullViewportScalingModes() throws {
        var launch = try Launch(["SCENE_GUI_PROJECT": project().path, "SCENE_JS_RUNTIME": "1"])
        launch.scaling = 1
        let portrait = CGRect(x: 0, y: 0, width: 100, height: 200)
        let fitted = CGPoint(x: 25, y: 85)
        XCTAssertEqual(try click(launch, bounds: portrait, at: fitted, probe: fitted), [255, 255, 255])
        let landscape = CGRect(x: 0, y: 0, width: 200, height: 100)
        for (scaling, y) in [(0, 35), (2, 20)] {
            launch.scaling = scaling
            let tile = CGPoint(x: 50, y: y)
            XCTAssertEqual(try click(launch, bounds: landscape, at: tile, probe: tile), [255, 255, 255])
        }
    }

    func testExtensionOwnedPresentationDoesNotApplyASecondFlip() throws {
        let manifest = try project()
        let root = manifest.deletingLastPathComponent()
        let entry = UUID().uuidString, token = UUID().uuidString + UUID().uuidString
        let session = root.appendingPathComponent(entry)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: false)
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "sessionToken": token])
            .write(to: session.appendingPathComponent("scene-request.json"))
        var launch = try Launch(["SCENE_GUI_PROJECT": manifest.path, "SCENE_JS_RUNTIME": "1",
                                 "KEIRA_SCENE_PRESENTATION_FLIP_X": "1"])
        launch.session = try NativeSession(entry: entry, path: session.appendingPathComponent("scene-session.json").path,
                                           token: token, display: nil, root: root)
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let tile = CGPoint(x: 25, y: 35)
        XCTAssertEqual(try click(launch, bounds: bounds, at: tile, probe: tile), [255, 255, 255])
    }
}
