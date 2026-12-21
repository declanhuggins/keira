import CoreImage
import XCTest
@testable import Keira

final class EditorSceneAuthoringTests: XCTestCase {
    private typealias Object = [String: Any]

    private func objects(_ project: WallpaperProject) throws -> [Object] {
        let bytes = try XCTUnwrap(ScenePackageExtractor().data(forEntryNamed: "scene.json",
                                                                  in: XCTUnwrap(project.scenePackageURL)))
        let scene = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? Object)
        return try XCTUnwrap(scene["objects"] as? [Object])
    }

    func testBlankSceneAndImageStartProduceIndependentEditablePackages() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let blank = try EditorSceneCopy(title: "  Sky  ", width: 1920, height: 1080, background: 0xff0080)
            XCTAssertTrue(blank.isNewScene)
            XCTAssertNil(EditorSceneStill.starterImage(blank))
            XCTAssertTrue(blank.source.canApply)
            XCTAssertEqual(blank.source.kind, .scene)
            XCTAssertEqual(blank.source.title, "Sky")
            XCTAssertEqual(blank.scene.size, CGSize(width: 1920, height: 1080))
            XCTAssertEqual(blank.scene.options.background, SIMD3(1, 0, 128.0 / 255))
            XCTAssertEqual(blank.scene.layers.map(\.name), ["Canvas"])
            let preview = try Data(contentsOf: XCTUnwrap(blank.source.previewURL))
            let input = root.appendingPathComponent("private file name.jpg")
            try preview.write(to: input)
            let photo = try EditorSceneCopy(title: "Photo", width: 1080, height: 1920, background: 0, imageURL: input)
            try FileManager.default.removeItem(at: input)
            XCTAssertEqual(EditorSceneStill.starterImage(photo)?.width, 640)
            XCTAssertEqual(photo.scene.layers.map(\.name), ["Canvas", "Background"])
            let layer = try XCTUnwrap(photo.scene.layers.last)
            XCTAssertEqual(layer.origin, CGPoint(x: 540, y: 960))
            XCTAssertEqual(layer.dimensions, CGSize(width: 640, height: 360))
            let scaled = try XCTUnwrap(layer.scaledSize)
            XCTAssertEqual(scaled.height, 1920, accuracy: 0.001)
            XCTAssertGreaterThan(scaled.width, 1080)
            let text = photo.scene.newLayer(id: 2, objectID: 3)
            let saved = try photo.publish(photo.scene.layers + [text], title: "Local", into: root)
            XCTAssertNil(saved.workshopID)
            XCTAssertTrue(saved.canApply)
            let reopened = try EditorSceneCopy(saved)
            XCTAssertFalse(reopened.isNewScene)
            XCTAssertEqual(reopened.scene.layers.map(\.kind), ["image", "image", "text"])
            let again = try reopened.publish(reopened.scene.layers, title: "Local 2", into: root)
            try FileManager.default.removeItem(at: saved.directoryURL)
            let extractor = ScenePackageExtractor()
            let pkg = try XCTUnwrap(again.scenePackageURL)
            let entries = try extractor.entries(in: pkg)
            XCTAssertEqual(entries.last?.path, "scene.json")
            XCTAssertFalse(entries.contains { $0.path.contains("private") })
            let photoBytes = try XCTUnwrap(extractor.data(forEntryNamed: "materials/base.jpg", in: pkg))
            XCTAssertEqual(try EditorMedia.imageSize(photoBytes).width, 640)
            XCTAssertEqual(try objects(again)[2]["text"] as? String, "Text")
        }
    }

    func testCurrentPreviewBecomesThumbnailOnlyForNewScene() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let scene = try EditorSceneCopy(title: "Canvas", width: 640, height: 360, background: 0)
            let red = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 1280, height: 720))
            let edited = try scene.publish(scene.scene.layers, title: "Edited", into: root, poster: red)
            let image = try Data(contentsOf: XCTUnwrap(edited.previewURL))
            XCTAssertEqual(try EditorMedia.imageSize(image).width, 640)
            XCTAssertNotEqual(image, try Data(contentsOf: XCTUnwrap(scene.source.previewURL)))
            let imported = try EditorSceneCopy(edited)
            let other = try imported.publish(imported.scene.layers, title: "Copy", into: root, poster: red.applyingFilter("CIColorInvert"))
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(other.previewURL)), image)
        }
    }

    func testRejectsInvalidCanvasSettingsAndLinkedArtwork() throws {
        XCTAssertThrowsError(try EditorSceneCopy(title: " ", width: 100, height: 100, background: 0))
        XCTAssertThrowsError(try EditorSceneCopy(title: "A", width: 63, height: 100, background: 0))
        XCTAssertThrowsError(try EditorSceneCopy(title: "A", width: 100, height: 8193, background: 0))
        XCTAssertThrowsError(try EditorSceneCopy(title: "A", width: 100, height: 100, background: -1))
        try withTemporaryDirectory { root in
            let source = try EditorSceneCopy(title: "Source", width: 128, height: 128, background: 0)
            let link = root.appendingPathComponent("image.jpg")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: XCTUnwrap(source.source.previewURL))
            XCTAssertThrowsError(try EditorSceneCopy(title: "A", width: 100, height: 100, background: 0, imageURL: link))
        }
    }

    func testPropertiesBindLayerDefaultsAndSurviveSoloReorderRenameAndDeletion() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let copy = try EditorSceneCopy(title: "Start", width: 1280, height: 720, background: 0)
            var label = copy.scene.newLayer(id: 1, objectID: 2)
            label.text = "Hello"
            label.alpha = 0.67
            label.textStyle.tint = SIMD3(0, 1, 0)
            label.controls.labels = [.text: "Message", .visible: "Show Greeting", .alpha: "", .color: "", .pointsize: ""]
            let layers = copy.scene.layers + [label]
            let solo = try copy.publish(layers, title: "Preview", into: root, soloID: 0, freezeParallax: true)
            XCTAssertEqual(try objects(solo)[1]["visible"] as? Bool, false)
            let saved = try copy.publish(layers, title: "Final", into: root)
            let properties = saved.properties
            XCTAssertEqual(properties.map(\.kind), [.bool, .slider, .color, .text, .slider])
            let visibility = try XCTUnwrap(properties.first)
            XCTAssertEqual(visibility.value, .bool(true))
            XCTAssertNil(visibility.displayCondition)
            XCTAssertEqual(properties[1].sliderPrecision, 2)
            XCTAssertEqual(properties[1].sliderStep, 0.01)
            XCTAssertEqual(properties[1].value, .number(0.67))
            XCTAssertEqual(properties[2].value, .string("0.0 1.0 0.0"))
            XCTAssertEqual(properties[3].title, "Message")
            XCTAssertEqual(properties[3].value, .string("Hello"))
            XCTAssertEqual(properties[4].maximum, 512)
            XCTAssertEqual(properties[4].displayCondition, "\(visibility.id).value == true")
            let object = try objects(saved)[1]
            for (field, property) in zip(EditorSceneControls.Field.allCases, properties) {
                let wrapper = try XCTUnwrap(object[field.rawValue] as? Object)
                XCTAssertEqual(wrapper["user"] as? String, property.id)
            }
            let reopened = try EditorSceneCopy(saved)
            var renamed = try XCTUnwrap(reopened.scene.layers.last)
            XCTAssertTrue(renamed.linkedFields.isEmpty)
            XCTAssertEqual(renamed.controls.labels, label.controls.labels)
            renamed.name = "Caption"
            renamed.text = "Revised"
            renamed.controls.labels.removeValue(forKey: .visible)
            let canvas = reopened.scene.layers[0]
            let revision = try reopened.publish([renamed, canvas], title: "Next", into: root)
            XCTAssertEqual(revision.properties.map(\.id), Array(properties.dropFirst().map(\.id)))
            XCTAssertTrue(revision.properties.allSatisfy { $0.displayCondition == nil })
            XCTAssertEqual(revision.properties[2].value, .string("Revised"))
            XCTAssertEqual(try objects(revision)[0]["visible"] as? Bool, true)
            let deleted = try reopened.publish([canvas], title: "No caption", into: root)
            XCTAssertTrue(deleted.properties.isEmpty)
        }
    }

    func testProtectsExistingBindingsAndAllocatesDistinctKeysAtCollisions() throws {
        let raw = Data(#"""
        {"general":{"orthogonalprojection":{"width":512,"height":256}},"objects":[
          {"id":8,"text":{"value":"Title","script":"return value;"},"visible":{"value":true,"user":"foreign"},
           "alpha":{"value":0.2,"animation":{"custom":true}}}
        ]}
        """#.utf8)
        let scene = try EditorSceneLayout(json: raw)
        var layer = scene.layers[0]
        for field in [EditorSceneControls.Field.visible, .text, .alpha] {
            XCTAssertFalse(layer.controls.allows(field, on: layer))
        }
        let original: Object = ["keira_0_color": ["type": "bool", "value": false], "foreign": ["type": "bool", "value": true]]
        var info: Object = ["general": ["properties": original]]
        layer.controls.labels = [.color: "Caption color"]
        var clone = layer
        clone.id = 1
        clone.objectID = 9
        let plan = try EditorSceneControls.Plan(original: scene.layers, layers: [layer, clone], manifest: &info)
        let json = try scene.applying([layer, clone], to: raw, controls: plan)
        let edited = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Object)
        let items = try XCTUnwrap(edited["objects"] as? [Object])
        let properties = try XCTUnwrap((info["general"] as? Object)?["properties"] as? Object)
        XCTAssertEqual(properties.count, 4)
        XCTAssertEqual((properties["keira_0_color"] as? Object)?["value"] as? Bool, false)
        let first = try XCTUnwrap((items[0]["color"] as? Object)?["user"] as? String)
        XCTAssertNotEqual(first, "keira_0_color")
        XCTAssertNotEqual(first, (items[1]["color"] as? Object)?["user"] as? String)
        XCTAssertEqual((items[0]["visible"] as? Object)?["user"] as? String, "foreign")
        XCTAssertEqual((items[0]["text"] as? Object)?["script"] as? String, "return value;")
        XCTAssertNotNil((items[0]["alpha"] as? Object)?["animation"])
        layer.controls.labels[.visible] = "Override"
        XCTAssertThrowsError(try EditorSceneControls.Plan(original: scene.layers, layers: [layer], manifest: &info))
        layer.controls.labels = [.color: String(repeating: "é", count: 65)]
        XCTAssertThrowsError(try EditorSceneControls.Plan(original: scene.layers, layers: [layer], manifest: &info))
        layer.controls.labels = [.color: ""]
        let full = Dictionary(uniqueKeysWithValues: (0..<512).map { ("property\($0)", ["type": "bool"]) })
        var crowded: Object = ["general": ["properties": full]]
        XCTAssertThrowsError(try EditorSceneControls.Plan(original: scene.layers, layers: [layer], manifest: &crowded))
    }
}
