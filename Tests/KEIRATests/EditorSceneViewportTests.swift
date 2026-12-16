import XCTest
@testable import KEIRA

final class EditorSceneViewportTests: XCTestCase {
    func testRevealingEmitterOutsideCanvasKeepsFrameVisibleAndDragTracksCursor() throws {
        let scene = try EditorSceneLayout(json: Data(#"""
        {"general":{"orthogonalprojection":{"width":3840,"height":2160}},"objects":[
            {"id":1,"particle":"particles/leaves.json","origin":"4800 2430 0","name":"Leaves (green)"},
            {"id":2,"particle":"particles/leaves.json","origin":"-220 -300 0","name":"Leaves (green)"},
            {"id":3,"sound":["wind.ogg"]}]}
        """#.utf8))
        let guides = EditorSceneGuide.make(scene.layers)
        XCTAssertEqual(guides.count, 2)
        var view = EditorSceneViewport(scene: scene.size, size: CGSize(width: 90, height: 80))
        view.reveal(guides[0].origin)
        view.size = CGSize(width: 620, height: 540)
        let bounds = CGRect(origin: .zero, size: view.size)
        let start = view.screen(guides[0].origin)
        XCTAssertTrue(bounds.contains(view.frame))
        XCTAssertTrue(bounds.insetBy(dx: 20, dy: 20).contains(start))
        XCTAssertGreaterThan(view.frame.width, 400)
        XCTAssertNil(view.pointer(start))
        let end = view.center
        let shift = guides[0].localDelta(CGSize(width: end.x - start.x, height: end.y - start.y), scale: view.scale)
        let moved = view.screen(CGPoint(x: guides[0].origin.x + shift.width, y: guides[0].origin.y + shift.height))
        XCTAssertEqual(moved.x, end.x, accuracy: 0.001)
        XCTAssertEqual(moved.y, end.y, accuracy: 0.001)
        view.fit(including: guides.map(\.origin))
        for guide in guides { XCTAssertTrue(bounds.contains(view.screen(guide.origin))) }
    }

    func testPinchAnchorsSceneAndNormalizesInteractivePointerWithinZoomedFrame() throws {
        var view = EditorSceneViewport(scene: CGSize(width: 640, height: 360), size: CGSize(width: 600, height: 700))
        view.pan = CGSize(width: 22, height: 18)
        let anchor = view.screen(CGPoint(x: 480, y: 90))
        view.magnify(by: 2.3, at: anchor)
        XCTAssertEqual(view.world(anchor).x, 480, accuracy: 0.0001)
        XCTAssertEqual(view.world(anchor).y, 90, accuracy: 0.0001)
        let normalized = try XCTUnwrap(view.pointer(anchor))
        XCTAssertEqual(normalized.x, 0.75, accuracy: 0.0001)
        XCTAssertEqual(normalized.y, 0.75, accuracy: 0.0001)
        let outside = CGPoint(x: view.frame.maxX + 30, y: view.frame.minY - 30)
        XCTAssertNil(view.pointer(outside))
        XCTAssertEqual(view.pointer(outside, clamp: true), CGPoint(x: 1, y: 0))
        view.magnify(by: 150, at: anchor)
        XCTAssertEqual(view.zoom, 16)
        view.fit()
        XCTAssertEqual(view.pan, .zero)
        XCTAssertEqual(view.zoom, 1)
    }

    func testEditModeFreezesParallaxWithoutChangingInteractiveOrSavedScene() throws {
        let json = Data(#"""
        {"general":{"orthogonalprojection":{"width":640,"height":360},
          "cameraparallax":{"user":"parallax","value":true}},
         "camera":{"parallax":{"enabled":true}},"objects":[{"origin":"120 200 0","image":"photo"}]}
        """#.utf8)
        let layout = try EditorSceneLayout(json: json)
        func object(_ data: Data) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let edit = try object(layout.applying(layout.layers, to: json, freezeParallax: true))
        let general = try XCTUnwrap(edit["general"] as? [String: Any])
        XCTAssertEqual(general["cameraparallax"] as? Bool, false)
        let camera = try XCTUnwrap(edit["camera"] as? [String: [String: Bool]])
        XCTAssertEqual(camera["parallax"]?["enabled"], false)
        let saved = try object(layout.applying(layout.layers, to: json))
        XCTAssertEqual(saved as NSDictionary, try object(json) as NSDictionary)
    }

    func testParentRotationAndScaleMapDragToLocalAxesAndRejectCycles() throws {
        let scene = try EditorSceneLayout(json: Data(#"""
        {"general":{"orthogonalprojection":{"width":640,"height":360}},"objects":[
            {"id":1,"origin":"600 100 0","scale":"2 3 1","angles":"0 0 90"},
            {"id":2,"parent":1,"particle":"leaves.json","origin":"0 -40 0"},
            {"id":3,"parent":4,"origin":"0 0 0"},{"id":4,"parent":3,"origin":"0 0 0"}]}
        """#.utf8))
        let guides = EditorSceneGuide.make(scene.layers)
        XCTAssertEqual(guides.map(\.id), [0, 1])
        let leaf = try XCTUnwrap(guides.last)
        XCTAssertEqual(leaf.origin.x, 720, accuracy: 0.001)
        let delta = leaf.localDelta(CGSize(width: -150, height: 0), scale: 0.5)
        XCTAssertEqual(delta.width, 0, accuracy: 0.001)
        XCTAssertEqual(delta.height, 100, accuracy: 0.001)
    }
}
