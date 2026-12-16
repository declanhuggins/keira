// SPDX-License-Identifier: MIT

import CoreImage
import SceneInput
@testable import SceneDrawing
import XCTest

final class SceneOptionsTests: XCTestCase {
    private func group(_ id: Int, _ token: String) -> Object {
        ["id": id, "empty": true, "visible": ["user": ["name": "choice", "condition": token],
                                              "value": token == "first"]]
    }

    private func options() -> [Object] {
        var objects = [Object]()
        for (index, token) in ["first", "second", "missing"].enumerated() {
            let id = index * 100
            let image = ["red.png", "blue.png", "absent.png"][index]
            for offset in 1...49 {
                objects.append(["image": image, "id": id + offset, "parent": id, "size": "16 16",
                                "alpha": ["value": 1, "script": "intentionally invalid source"]])
            }
            objects.append(group(id, token))
        }
        return objects
    }

    func testChoiceChangesRebuildFromOriginalDataAndRollBackFailures() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        for (file, color) in [("red.png", CIColor.red), ("blue.png", .blue)] {
            try context.writePNGRepresentation(of: CIImage(color: color).cropped(to: frame),
                                               to: directory.appendingPathComponent(file), format: .RGBA8,
                                               colorSpace: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)))
        }
        let path = directory.appendingPathComponent("scene.json")
        let materials = directory.appendingPathComponent("materials")
        try FileManager.default.createDirectory(at: materials, withIntermediateDirectories: false)
        let badMaterial: Object = ["passes": [["shader": "genericimage2", "textures": ["absent.png"],
            "constantshadervalues": ["alpha": ["script": "disabled", "value": 1]]]]]
        try JSONSerialization.data(withJSONObject: badMaterial).write(to: materials.appendingPathComponent("bad.json"))
        try JSONSerialization.data(withJSONObject: ["material": "materials/bad.json"])
            .write(to: directory.appendingPathComponent("missing.json"))
        var records = options()
        records[100]["image"] = "missing.json"
        let bytes = try JSONSerialization.data(withJSONObject: ["objects": records])
        try bytes.write(to: path)
        let archive = try SceneArchive(manifestURL: path)
        XCTAssertThrowsError(try SceneComposition(archive: archive))
        XCTAssertThrowsError(try SceneComposition(archive: archive, sceneScriptEnabled: true, useSavedScriptValues: true))
        let scene = try SceneComposition(archive: archive, useSavedScriptValues: true)
        func color() throws -> [UInt8] {
            let image = try scene.frame(at: 0, size: frame.size, pointer: nil)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            return pixel
        }
        XCTAssertEqual(scene.disabledScriptCount, 49)
        XCTAssertEqual(try color(), [255, 0, 0, 255])
        try scene.update(properties: ["choice": "second"])
        XCTAssertEqual(try color(), [0, 0, 255, 255])
        XCTAssertThrowsError(try scene.update(properties: ["choice": "missing"]))
        XCTAssertEqual(try color(), [0, 0, 255, 255])
        XCTAssertEqual(scene.disabledScriptCount, 49)
        try scene.update(properties: [:])
        XCTAssertEqual(try color(), [255, 0, 0, 255])
    }

    func testOptionSoundKeepsAncestorsAndRootSentinel() throws {
        var objects = options()
        objects[149]["parent"] = -1
        objects[120] = ["id": 221, "sound": "silent.wav", "startsilent": true, "parent": 222]
        objects[121] = ["id": 222, "empty": true, "parent": 200]
        let variant = try SceneOptions(objects, bindings: Bindings(["choice": "first"]))
        let ids = variant.selected.compactMap { $0["id"] as? Int }
        XCTAssertEqual(Array(ids.suffix(3)), [221, 222, 200])
        XCTAssertEqual(ids.count, 53)
    }

    func testAllBranchesValidateWithActiveGraphAndScriptCaps() throws {
        let bindings = try Bindings([:])
        func validate(_ objects: [Object]) throws {
            let bytes = try JSONSerialization.data(withJSONObject: ["objects": objects])
            _ = try document(bytes, limit: 8_388_608, selecting: bindings, onDisabledScript: {})
        }
        let base = options()
        try validate(base)
        var invalid = base
        invalid[120]["alpha"] = ["script": String(repeating: "x", count: 16_385)]
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        invalid[120]["parent"] = 221
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        invalid[120]["id"] = 1
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        for i in 0..<20 { invalid[i]["color"] = ["script": "x"] }
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        for i in 50..<70 { invalid[i]["color"] = ["script": "x"] }
        XCTAssertThrowsError(try validate(invalid))
        invalid = base
        for i in invalid.indices { invalid[i].removeValue(forKey: "visible") }
        XCTAssertThrowsError(try validate(invalid))
        XCTAssertThrowsError(try SceneOptions(Array(repeating: [:], count: 513), bindings: bindings))
    }
}
