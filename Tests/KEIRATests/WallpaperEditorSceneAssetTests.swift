import AppKit
import XCTest
@testable import KEIRA

final class WallpaperEditorSceneAssetTests: XCTestCase {
    @MainActor
    func testImageLayerClonesItsOwnMaterialAndTextureWhenSavingAndReopening() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let source = root.appendingPathComponent("12345")
            try writeJSON(["type": "scene", "title": "Original", "file": "scene.json", "workshopid": "12345"],
                          to: source.appendingPathComponent("project.json"))
            let json = Data(#"""
            {"general":{"orthogonalprojection":{"width":640,"height":360}},"objects":[{"text":"Title","id":1}]}
            """#.utf8)
            var package = Data([8, 0, 0, 0]) + Data("PKGV0023".utf8)
            package += [UInt32(1), 10].withUnsafeBytes { Data($0) }
            package += Data("scene.json".utf8)
            package += [UInt32(0), UInt32(json.count)].withUnsafeBytes { Data($0) }
            package += json
            let sourcePackage = source.appendingPathComponent("scene.pkg")
            try package.write(to: sourcePackage)

            let copy = try EditorSceneCopy(ProjectParser().parse(directoryURL: source))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 8,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            let input = root.appendingPathComponent("Image with spaces.png")
            let bytes = try XCTUnwrap(bitmap.bitmapData)
            memset(bytes, 255, bitmap.bytesPerRow * bitmap.pixelsHigh)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: input)
            let asset = try EditorSceneAsset(url: input)
            try FileManager.default.removeItem(at: input)
            XCTAssertEqual(asset.name, "Image with spaces")
            XCTAssertEqual(asset.size, CGSize(width: 4, height: 8))
            let first = copy.scene.newLayer(id: 1, objectID: 2, asset: asset)
            let second = copy.scene.newLayer(id: 2, objectID: 3, asset: asset)
            let saved = try copy.publish(copy.scene.layers + [first, second], title: "My copy", into: root)
            XCTAssertEqual(try Data(contentsOf: sourcePackage), package)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path).sorted(),
                           ["project.json", "scene.pkg"])
            let reopened = try EditorSceneCopy(saved)
            XCTAssertEqual(reopened.scene.layers.map(\.kind), ["text", "image", "image"])
            let again = try reopened.publish(reopened.scene.layers, title: "Again", into: root)
            try FileManager.default.removeItem(at: saved.directoryURL)
            let scene = try XCTUnwrap(ScenePackageExtractor().data(forEntryNamed: "scene.json",
                                                                    in: XCTUnwrap(again.scenePackageURL)))
            typealias Object = [String: Any]
            let objects = try XCTUnwrap((JSONSerialization.jsonObject(with: scene) as? Object)?["objects"] as? [Object])
            let path = try XCTUnwrap(objects[1]["image"] as? String)
            XCTAssertEqual(objects[2]["image"] as? String, path)
            XCTAssertFalse(path.contains(input.lastPathComponent))
            func read(_ path: String) throws -> Data {
                try Data(contentsOf: again.directoryURL.appendingPathComponent(path))
            }
            let model = try XCTUnwrap(JSONSerialization.jsonObject(with: read(path)) as? Object)
            let materialPath = try XCTUnwrap(model["material"] as? String)
            let material = try XCTUnwrap(JSONSerialization.jsonObject(with: read(materialPath)) as? Object)
            let pass = try XCTUnwrap((material["passes"] as? [Object])?.first)
            XCTAssertEqual(pass["shader"] as? String, "genericimage2")
            let texturePath = try XCTUnwrap((pass["textures"] as? [String])?.first)
            let size = try EditorMedia.imageSize(read(texturePath))
            XCTAssertEqual(size.width, 4)
            XCTAssertEqual(size.height, 8)
        }
    }

    func testImageImportRejectsUnexpectedContentsAndLinks() throws {
        try withTemporaryDirectory { root in
            let input = root.appendingPathComponent("invalid.jpg")
            try writeUTF8("Invalid", to: input)
            XCTAssertThrowsError(try EditorSceneAsset(url: input))
            let link = root.appendingPathComponent("link.png")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: input)
            XCTAssertThrowsError(try EditorSceneAsset(url: link)) { error in
                XCTAssertTrue(error.localizedDescription.contains("symbolic links"))
            }
        }
    }
}
