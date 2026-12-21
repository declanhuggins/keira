import AppKit
import XCTest
@testable import KEIRA

@MainActor
final class EditorSceneMaskTests: XCTestCase {
    private typealias Object = [String: Any]
    private typealias Effect = EditorSceneEffects.Effect

    private func effect(_ file: String = "effects/opacity/effect.json", pass: Object = [:]) throws -> Effect {
        try XCTUnwrap(Effect(["file": file, "passes": [pass]]))
    }

    private func maskPNG() throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite,
            bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try XCTUnwrap(bitmap.bitmapData)
        memset(bytes, 0, bitmap.bytesPerRow * 4)
        memset(bytes.advanced(by: bitmap.bytesPerRow * 4), 255, bitmap.bytesPerRow * 4)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testPaintableEffectsWriteOnlyTheMaskTextureAndRetainConstants() throws {
        let data = try maskPNG()
        let mask = try EditorSceneAsset(mask: data)
        let folder = mask.directory.lastPathComponent
        XCTAssertTrue(folder.hasPrefix("keira-mask-"))
        let uuid = try XCTUnwrap(UUID(uuidString: String(folder.dropFirst("keira-mask-".count))))
        XCTAssertEqual(folder, "keira-mask-" + uuid.uuidString.lowercased())
        XCTAssertEqual(try Data(contentsOf: mask.directory.appendingPathComponent("mask.png")), data)
        for file in ["effects/opacity/effect.json", "effects/tint/effect.json"] {
            XCTAssertTrue(try effect(file).canPaintMask)
            var item = try effect(file, pass: ["textures": [Any](), "constantshadervalues": ["alpha": 0.75]])
            XCTAssertTrue(item.canPaintMask)
            item.paintedMask = mask
            let encoded = try item.encode()
            let pass = try XCTUnwrap((encoded["passes"] as? [Object])?.first)
            let slots = try XCTUnwrap(pass["textures"] as? [Any])
            XCTAssertEqual(slots.count, 2)
            XCTAssertTrue(slots.first is NSNull)
            XCTAssertEqual(slots.last as? String, folder + "/mask.png")
            XCTAssertEqual((pass["constantshadervalues"] as? Object)?["alpha"] as? Double, 0.75)
            XCTAssertTrue(try XCTUnwrap(Effect(encoded)).canPaintMask)
        }
        XCTAssertThrowsError(try EditorSceneAsset(mask: Data("invalid".utf8)))
    }

    func testRepaintingAndRemovingACopiedMaskLeavesOriginalIntact() throws {
        let source = try maskPNG()
        let brush = try EditorPaintedMask(photo: source, mask: nil)
        brush.fill(reveal: false)
        brush.paint(CGPoint(x: 0.25, y: 0.25), diameter: 3, reveal: true, amount: 0.5)
        brush.endStroke()
        let bytes = try brush.png()
        let reopened = try EditorPaintedMask(photo: source, mask: bytes)
        let pixels = try XCTUnwrap(reopened.image.dataProvider?.data)
        let pointer = try XCTUnwrap(CFDataGetBytePtr(pixels))
        XCTAssertEqual(Int(pointer[2 * reopened.image.bytesPerRow + 4]), 128, accuracy: 1)
        XCTAssertEqual(pointer[6 * reopened.image.bytesPerRow + 4], 0)

        var original = try effect()
        original.paintedMask = try EditorSceneAsset(mask: bytes)
        var copy = try XCTUnwrap(Effect(original.encode()))
        XCTAssertTrue(copy.hasMask)
        copy.removeMask = true
        let pass = try XCTUnwrap((try copy.encode()["passes"] as? [Object])?.first)
        XCTAssertNil(pass["textures"])
        XCTAssertFalse(copy.hasMask)
        XCTAssertTrue(original.hasMask)
        XCTAssertTrue(try XCTUnwrap(Effect(original.encode())).hasMask)
    }

    func testUnsupportedPassesBindingsAndForeignTextureSlotsSurviveUnchanged() throws {
        let valid = "keira-mask-12345678-1234-1234-1234-123456789abc/mask.png"
        let invalid: [Any] = [
            [NSNull(), "materials/custom.png"], ["original", valid], [NSNull(), valid, "other"],
            [NSNull(), ["value": valid, "user": "mask"]], ["value": [NSNull(), valid], "script": "return value;"],
            [NSNull(), "../" + valid], [NSNull(), valid + "/../mask.png"], [NSNull(), valid + ".jpg"],
            [NSNull(), "keira-mask-not-a-uuid/mask.png"], [NSNull(), valid.replacingOccurrences(of: "/", with: "\\")],
            [NSNull(), valid.replacingOccurrences(of: "abc", with: "ABC")], [NSNull(), "file:///" + valid]
        ]
        for value in invalid {
            let item = try effect(pass: ["textures": value])
            XCTAssertFalse(item.canPaintMask, "\(value)")
            let original = try XCTUnwrap(JSONSerialization.jsonObject(with: item.source) as? NSDictionary)
            XCTAssertEqual(try item.encode() as NSDictionary, original)
        }
        XCTAssertFalse(try effect("effects/unknown/effect.json").canPaintMask)
        XCTAssertFalse(try effect("../effects/tint/effect.json").canPaintMask)
        let multi = try XCTUnwrap(Effect(["file": "effects/tint/effect.json", "passes": [Object(), Object()]]))
        XCTAssertFalse(multi.canPaintMask)
    }

    func testNewScenePhotoAndInsertedImageReopenWithTheirPaintedMasks() throws {
        try withTemporaryDirectory { temp in
            let root = temp.resolvingSymlinksInPath()
            let blank = try EditorSceneCopy(title: "Source", width: 640, height: 360, background: 0x77AAFF)
            let photo = try XCTUnwrap(blank.source.previewURL)
            let copy = try EditorSceneCopy(title: "Test", width: 640, height: 360, background: 0, imageURL: photo)
            let asset = try EditorSceneAsset(url: photo)
            var layers = copy.scene.layers
            layers.append(copy.scene.newLayer(id: 2, objectID: 3, asset: asset))
            let png = try maskPNG()
            var photos = [Data]()
            for i in [1, 2] {
                var item = try effect(i == 1 ? "effects/opacity/effect.json" : "effects/tint/effect.json")
                let source = try copy.maskSource(for: layers[i], effect: item)
                XCTAssertNil(source.mask)
                XCTAssertEqual(try EditorMedia.imageSize(source.photo).width, 640)
                photos.append(source.photo)
                item.paintedMask = try EditorSceneAsset(mask: png)
                layers[i].effects.stack.append(item)
                XCTAssertEqual(try copy.maskSource(for: layers[i], effect: item).mask, png)
            }
            let saved = try copy.publish(layers, title: "Painted", into: root)
            let reopened = try EditorSceneCopy(saved)
            try FileManager.default.removeItem(at: saved.directoryURL)
            for i in [1, 2] {
                let layer = reopened.scene.layers[i]
                let item = try XCTUnwrap(layer.effects.stack.last)
                XCTAssertTrue(item.canPaintMask)
                let source = try reopened.maskSource(for: layer, effect: item)
                XCTAssertEqual(source.photo, photos[i - 1])
                XCTAssertEqual(source.mask, png)
            }
            let missing = "keira-mask-\(UUID().uuidString.lowercased())/mask.png"
            let unknown = try effect(pass: ["textures": [NSNull(), missing]])
            XCTAssertThrowsError(try reopened.maskSource(for: reopened.scene.layers[1], effect: unknown))
            let text = reopened.scene.newLayer(id: 3, objectID: 4)
            XCTAssertThrowsError(try reopened.maskSource(for: text, effect: effect()))
        }
    }
}
