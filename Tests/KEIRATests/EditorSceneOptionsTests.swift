import XCTest
@testable import KEIRA

final class EditorSceneOptionsTests: XCTestCase {
    private typealias Object = [String: Any]
    private let source = Data(#"""
        {"general":{"orthogonalprojection":{"width":640,"height":360},
          "clearcolor":{"user":"background","value":[0.1,0.2,0.3,0.4]},
          "cameraparallaxamount":{"value":0.4,"script":"original"},
          "camerashake":true,"bloomhdr":true,"other":{"a":1}},
          "objects":[
            {"name":"Sky","id":42,"image":"sky","origin":"10 20 0","angles":"0 0 90","scale":"-1 1 1",
             "size":"200 100","color":{"user":"tint","value":"1 1 1 0.9"},
             "parallaxDepth":{"value":[1,0],"user":"depth"}},
            {"parent":42,"text":"Label","parallaxdepth":"0.2 0.3"},
            {"sound":"song.ogg"}]}
        """#.utf8)

    private func object(_ data: Data) throws -> Object {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
    }

    func testCameraEditsRetainBindingsAndOnlyFreezeMotionInEditPreview() throws {
        let scene = try EditorSceneLayout(json: source)
        var options = scene.options
        XCTAssertTrue(options[enabled: .bloom])
        XCTAssertTrue(options[enabled: .shake])
        XCTAssertFalse(options[enabled: .parallax])
        XCTAssertTrue(options.linked.contains("cameraparallaxamount"))
        options[enabled: .parallax] = true
        options[.amount] = 1.25
        options[.influence] = -0.5
        options[.delay] = 0.4
        options[.speed] = 3
        options.background = SIMD3(0.4, 0.2, 0.8)
        options[.hdrStrength] = 2
        options[.levels] = 3
        let preview = try object(scene.applying(scene.layers, to: source, freezeParallax: true, options: options))
        let frozen = try XCTUnwrap(preview["general"] as? Object)
        XCTAssertEqual(frozen["cameraparallax"] as? Bool, false)
        XCTAssertEqual(frozen["camerashake"] as? Bool, false)
        XCTAssertEqual(frozen["bloomhdrstrength"] as? Double, 2)
        let saved = try scene.applying(scene.layers, to: source, options: options)
        let general = try XCTUnwrap(try object(saved)["general"] as? Object)
        XCTAssertNil(general["bloom"])
        XCTAssertEqual(general["other"] as? [String: Int], ["a": 1])
        let color = try XCTUnwrap(general["clearcolor"] as? Object)
        XCTAssertEqual(color["value"] as? [Double], [0.4, 0.2, 0.8, 0.4])
        XCTAssertEqual(color["user"] as? String, "background")
        let amount = try XCTUnwrap(general["cameraparallaxamount"] as? Object)
        XCTAssertEqual(amount["script"] as? String, "original")
        XCTAssertEqual(try EditorSceneLayout(json: saved).options, options)
        let unchanged = try scene.applying(scene.layers, to: source, options: scene.options)
        XCTAssertEqual(try object(unchanged) as NSDictionary, try object(source) as NSDictionary)
    }

    func testChangingHDRKeepsImplicitBloomIndependentAndRejectsInvalidEdits() throws {
        let scene = try EditorSceneLayout(json: source)
        var options = scene.options
        options[enabled: .hdr] = false
        let data = try scene.applying(scene.layers, to: source, options: options)
        XCTAssertTrue(try EditorSceneLayout(json: data).options[enabled: .bloom])
        for (field, value) in [(EditorSceneOptions.Field.levels, 1.5), (.influence, -2), (.delay, .infinity)] {
            var invalid = options
            invalid[field] = value
            XCTAssertThrowsError(try scene.applying(scene.layers, to: source, options: invalid))
        }
        options.bloomTint = SIMD3(.nan, 0, 0)
        XCTAssertThrowsError(try scene.applying(scene.layers, to: source, options: options))
    }

    func testLayerDepthTintAndBlendRoundTripWithoutEditingChildrenOrLinks() throws {
        let scene = try EditorSceneLayout(json: source)
        var edits = scene.layers
        XCTAssertNil(edits[1].parallaxDepth)
        XCTAssertNil(edits[2].parallaxDepth)
        XCTAssertTrue(edits[0].linkedFields.contains("parallaxDepth"))
        edits[0].parallaxDepth = CGPoint(x: 0, y: -0.5)
        edits[0].imageTint = SIMD3(1, 0.2, 0)
        edits[0].imageBlend = .screen
        let data = try scene.applying(edits, to: source)
        let layers = try XCTUnwrap(try object(data)["objects"] as? [Object])
        XCTAssertNil(layers[0]["parallaxdepth"])
        let depth = try XCTUnwrap(layers[0]["parallaxDepth"] as? Object)
        XCTAssertEqual(depth["value"] as? [Double], [0, -0.5])
        XCTAssertEqual(depth["user"] as? String, "depth")
        let color = try XCTUnwrap(layers[0]["color"] as? Object)
        XCTAssertEqual(color["user"] as? String, "tint")
        XCTAssertEqual(color["value"] as? String, "1.0 0.2 0.0 0.9")
        XCTAssertEqual(layers[1]["parallaxdepth"] as? String, "0.2 0.3")
        let reopened = try EditorSceneLayout(json: data)
        XCTAssertEqual(reopened.layers[0].imageBlend, .screen)
        XCTAssertEqual(reopened.layers[0].parallaxDepth, edits[0].parallaxDepth)
        edits[0].manualFields.insert("parallaxDepth")
        let manual = try object(scene.applying(edits, to: source))
        XCTAssertEqual((manual["objects"] as? [Object])?[0]["parallaxDepth"] as? [Double], [0, -0.5])
        edits[0].parallaxDepth = CGPoint(x: 101, y: 0)
        XCTAssertThrowsError(try scene.applying(edits, to: source))
    }

    func testFitFillAndFilteringRespectRotatedImageAndLayerIdentity() throws {
        let scene = try EditorSceneLayout(json: source)
        let sky = scene.layers[0]
        XCTAssertTrue(sky.matches("sKy"))
        XCTAssertTrue(sky.matches("IMAGE"))
        XCTAssertTrue(sky.matches("42"))
        XCTAssertFalse(sky.matches("label"))
        let fit = try XCTUnwrap(sky.placed(.fit, on: scene.size))
        XCTAssertEqual(fit.origin, CGPoint(x: 320, y: 180))
        XCTAssertEqual(try XCTUnwrap(fit.scale).x, -1.8, accuracy: 1e-6)
        let fill = try XCTUnwrap(sky.placed(.fill, on: scene.size))
        XCTAssertEqual(try XCTUnwrap(fill.scale).y, 6.4, accuracy: 1e-6)
        XCTAssertNil(scene.layers[1].placed(.center, on: scene.size))
        XCTAssertNil(scene.layers[2].placed(.fill, on: scene.size))
    }

    func testAnchoredImagePlacementMatchesMirroredRotatedBounds() throws {
        let scene = try EditorSceneLayout(json: source)
        var sky = scene.layers[0]
        sky.imageAnchor = .topright
        let moved = try XCTUnwrap(sky.placed(.center, on: scene.size))
        XCTAssertTrue(moved.contains(CGPoint(x: 320, y: 180)))
        XCTAssertFalse(moved.contains(CGPoint(x: 390, y: 180)))
        let guide = try XCTUnwrap(EditorSceneGuide.make([moved]).first)
        XCTAssertEqual(guide.corners.map(\.x).reduce(0, +) / 4, 320, accuracy: 1e-6)
        XCTAssertEqual(guide.corners.map(\.y).reduce(0, +) / 4, 180, accuracy: 1e-6)
        let saved = try scene.applying([moved], to: source)
        let savedLayer = try XCTUnwrap(try EditorSceneLayout(json: saved).layers.first)
        XCTAssertEqual(savedLayer.imageAnchor, .topright)
        XCTAssertEqual(savedLayer.dimensions, sky.dimensions)
    }

    func testSnapUsesScreenToleranceAndMapsParentAxes() throws {
        let scene = try EditorSceneLayout(json: source)
        let child = try XCTUnwrap(EditorSceneGuide.make(scene.layers).first { $0.id == 1 })
        var view = EditorSceneViewport(scene: scene.size, size: CGSize(width: 668, height: 388))
        let world = CGPoint(x: 324, y: 358)
        let local = world.applying(child.parent.inverted())
        let snap = child.snapped(local, in: view)
        XCTAssertEqual(snap.guides.x, 320)
        XCTAssertEqual(snap.guides.y, 360)
        let moved = snap.origin.applying(child.parent)
        XCTAssertEqual(moved.x, 320, accuracy: 1e-6)
        XCTAssertEqual(moved.y, 360, accuracy: 1e-6)
        view.zoom = 4
        let free = child.snapped(local, in: view)
        XCTAssertNil(free.guides.x)
        XCTAssertNil(free.guides.y)
        XCTAssertEqual(free.origin, local)
    }
}
