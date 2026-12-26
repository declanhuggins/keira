// SPDX-License-Identifier: MIT

import Foundation
import SceneInput
import XCTest

final class SceneUtilityLayerTests: XCTestCase {
    private typealias Object = [String: Any]

    private func descriptor(_ path: String, in archive: SceneArchive) throws -> Object {
        let bytes = try archive.data(at: path)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? Object)
    }

    private func pass(_ path: String, in archive: SceneArchive) throws -> Object {
        let passes = try XCTUnwrap(descriptor(path, in: archive)["passes"] as? [Object])
        XCTAssertEqual(passes.count, 1)
        return try XCTUnwrap(passes.first)
    }

    func testStandaloneLayerOperations() throws {
        let project = try FixtureDirectory()
        let archive = try SceneArchive(manifestURL: project.write("scene.json", "{}"))
        XCTAssertFalse(archive.hasSharedAssets)
        for (name, operation) in [
            ("composelayer", "composelayer"), ("projectlayer", "composelayer"),
            ("composelayer_depthtest", "composelayer"), ("fullscreenlayer", "passthrough"),
            ("solidlayer", "flat"), ("solidlayer_depthtest", "flat")
        ] {
            let model = try descriptor("Models\\Util\\\(name).JSON", in: archive)
            XCTAssertEqual(model["fullscreen"] as? Bool ?? false, name == "fullscreenlayer")
            XCTAssertEqual(model["solidlayer"] as? Bool ?? false, operation == "flat")
            XCTAssertEqual(model["passthrough"] as? Bool ?? false, operation != "flat")
            let path = try XCTUnwrap(model["material"] as? String)
            let stage = try pass(path, in: archive)
            XCTAssertEqual(stage["shader"] as? String, operation)
            XCTAssertEqual(stage["depthtest"] as? String, name.hasSuffix("_depthtest") ? "enabled" : "disabled")
            if operation != "flat" { XCTAssertEqual(stage["textures"] as? [String], ["_rt_FullFrameBuffer"]) }
        }
        for (suffix, shader) in [("", "genericimage2"), ("_4", "genericimage4")] {
            let image = try pass("materials/util/solidlayer_instance\(suffix).json", in: archive)
            XCTAssertEqual(image["shader"] as? String, shader)
            XCTAssertEqual(image["textures"] as? [String], ["util/white"])
            XCTAssertEqual(image["depthwrite"] as? String, "disabled")
        }
        let background = try pass("materials/util/effectcomposebackground.json", in: archive)
        let textures = try XCTUnwrap(background["textures"] as? [Any])
        XCTAssertTrue(textures.first is NSNull)
        XCTAssertEqual(textures.last as? String, "_rt_FullFrameBuffer")
    }

    func testProjectAndExplicitSharedFilesRetainPrecedence() throws {
        let project = try FixtureDirectory()
        let shared = try FixtureDirectory()
        let path = "materials/util/composelayer.json"
        let scene = try project.write("scene.json", "{}")
        let explicit = try SceneArchive(manifestURL: scene, assetsURL: shared.url)
        XCTAssertTrue(explicit.hasSharedAssets)
        XCTAssertThrowsError(try explicit.data(at: path)) {
            XCTAssertEqual($0 as? SceneInputError, .missing(path))
        }
        try shared.write(path, "shared")
        XCTAssertEqual(try explicit.data(at: path), Data("shared".utf8))
        try project.write(path, "loose")
        XCTAssertEqual(try explicit.data(at: path), Data("loose".utf8))
        let standalone = try SceneArchive(manifestURL: scene)
        let model = try descriptor("models/util/projectlayer.json", in: standalone)
        XCTAssertEqual(model["material"] as? String, path)
        XCTAssertEqual(try standalone.data(at: path), Data("loose".utf8))
        let packed = try project.write("scene.pkg", package([(path, Data("packed".utf8))]))
        XCTAssertEqual(try SceneArchive(manifestURL: packed).data(at: path), Data("packed".utf8))
    }

    func testFallbackNeverMasksUnsafeInputsOrMissingScene() throws {
        let project = try FixtureDirectory()
        let path = "models/util/solidlayer.json"
        let manifest = try project.write("project.json", #"{"type":"scene","file":"models/util/solidlayer.json"}"#)
        let archive = try SceneArchive(manifestURL: manifest)
        XCTAssertThrowsError(try archive.sceneData())
        for unsafe in ["models/../" + path, "models/util//solidlayer.json", "/" + path] {
            XCTAssertThrowsError(try archive.data(at: unsafe)) {
                XCTAssertEqual($0 as? SceneInputError, .unsafePath)
            }
        }
        for other in ["other/" + path, "models/util/solidlayer_custom.json", "shaders/flat.frag"] {
            XCTAssertThrowsError(try archive.data(at: other)) {
                XCTAssertEqual($0 as? SceneInputError, .missing(other))
            }
        }
        let oversized = try project.write("materials/util/solidlayer.json", Data())
        let handle = try FileHandle(forWritingTo: oversized)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 16 * 1024 * 1024 + 1)
        XCTAssertThrowsError(try archive.data(at: "materials/util/solidlayer.json")) {
            XCTAssertEqual($0 as? SceneInputError, .limitExceeded("resource size"))
        }
        let link = project.url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: manifest)
        XCTAssertThrowsError(try archive.data(at: path)) {
            XCTAssertEqual($0 as? SceneInputError, .unsafePath)
        }
    }
}
