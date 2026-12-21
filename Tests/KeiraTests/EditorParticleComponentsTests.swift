import XCTest
@testable import Keira

final class EditorParticleComponentsTests: XCTestCase {
    typealias Object = [String: Any]
    typealias Model = EditorParticleComponents

    private func read(_ url: URL) throws -> Object {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
    }

    func testCustomSystemReopensAndCanBeEditedWithoutChangingItsDuplicate() throws {
        try withTemporaryDirectory { directory in
            let root = directory.resolvingSymlinksInPath()
            let source = try EditorSceneCopy(title: "Sky", width: 1920, height: 1080, background: 0)
            let preset = try EditorSceneAsset(particle: .snow, canvas: source.scene.size)
            var first = source.scene.newLayer(id: 1, objectID: 2, asset: preset)
            var second = first
            second.id = 2
            second.objectID = 3
            var model = try XCTUnwrap(first.particles.system)
            model.renderer = .both
            model.shape = .sphere
            model.offsetY = 0
            model.radius = .init(60, 140)
            model.burst = 12
            model.velocityY = .init(-10, 20)
            model.spin = .init(-100, 100)
            model.force = .vortex
            model.turbulence = 50
            model.audio = true
            model.lastBand = 4
            model.child = .death
            model.childBurst = 8
            model.childChance = 0.25
            first.particles.replacement = try EditorSceneAsset(components: model)
            first.particles.fields[.count]?.values = [2]
            let saved = try source.publish(source.scene.layers + [first, second], title: "Custom", into: root)
            let reopened = try EditorSceneCopy(saved)
            var layers = reopened.scene.layers
            XCTAssertEqual(layers[1].particles.system, model)
            XCTAssertEqual(layers[1].particles.fields[.count]?.values, [2])
            XCTAssertEqual(layers[2].particles.system, preset.particleComponents)
            XCTAssertNil(layers[1].particles.replacement)
            let pkg = try XCTUnwrap(saved.scenePackageURL)
            let json = try XCTUnwrap(ScenePackageExtractor().data(forEntryNamed: "scene.json", in: pkg))
            let scene = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Object)
            let objects = try XCTUnwrap(scene["objects"] as? [Object])
            let path = try XCTUnwrap(objects[1]["particle"] as? String)
            XCTAssertNotEqual(path, objects[2]["particle"] as? String)
            let system = try read(saved.directoryURL.appendingPathComponent(path))
            let emitter = try XCTUnwrap((system["emitter"] as? [Object])?.first)
            XCTAssertEqual(emitter["name"] as? String, "sphererandom")
            XCTAssertEqual(emitter["instantaneous"] as? Int, 12)
            let renderers = try XCTUnwrap(system["renderer"] as? [Object])
            XCTAssertEqual(renderers.compactMap { $0["name"] as? String }, ["sprite", "spritetrail"])
            let operators = try XCTUnwrap(system["operator"] as? [Object])
            let vortex = try XCTUnwrap(operators.first { $0["name"] as? String == "vortex" })
            XCTAssertEqual(vortex["audioprocessingfrequencyend"] as? Int, 4)
            XCTAssertEqual(vortex["controlpoint"] as? Int, 1)
            let child = try XCTUnwrap((system["children"] as? [Object])?.first)
            XCTAssertEqual(child["type"] as? String, "eventdeath")
            XCTAssertEqual(child["probability"] as? Double, 0.25)
            let sparks = try read(saved.directoryURL.appendingPathComponent(XCTUnwrap(child["name"] as? String)))
            XCTAssertEqual(sparks["maxcount"] as? Int, 8)

            model.renderer = .ropeTrail
            model.child = .follow
            layers[1].particles.replacement = try EditorSceneAsset(components: model)
            let next = try reopened.publish(layers, title: "New Style", into: root)
            try FileManager.default.removeItem(at: saved.directoryURL)
            let revised = try EditorSceneCopy(next)
            XCTAssertEqual(revised.scene.layers[1].particles.system, model)
            XCTAssertEqual(revised.scene.layers[2].particles.system, preset.particleComponents)
            let replacement = try XCTUnwrap(layers[1].particles.replacement?.object["particle"] as? String)
            let changed = try read(next.directoryURL.appendingPathComponent(replacement))
            XCTAssertEqual((changed["renderer"] as? [Object])?.first?["name"] as? String, "ropetrail")
        }
    }

    func testImportedEmitterStaysIntactUntilExplicitReplacement() throws {
        let instance: Object = ["count": ["user": "density", "value": 0.75], "unknown": 123]
        var raw: Object = ["particle": "particles/source.json", "instanceoverride": instance]
        var imported = EditorSceneParticles(object: raw)
        XCTAssertTrue(imported.canReplace)
        XCTAssertNil(imported.system)
        try imported.apply(to: &raw)
        XCTAssertNil(raw["keiraparticles"])
        XCTAssertEqual(raw["particle"] as? String, "particles/source.json")
        let replacement = Model(texture: .stars)
        imported.replacement = try EditorSceneAsset(components: replacement)
        try imported.apply(to: &raw)
        XCTAssertEqual(EditorSceneParticles(object: raw).system, replacement)
        XCTAssertEqual(raw["instanceoverride"] as? NSDictionary, instance as NSDictionary)
        XCTAssertFalse(EditorSceneParticles(object: ["particle": ["user": "linked"]]).canReplace)
    }

    func testInvalidOrUnrecognizedMetadataCannotDriveGeneration() throws {
        let model = Model(texture: .rain)
        let asset = try EditorSceneAsset(components: model)
        var raw = asset.object
        XCTAssertEqual(Model.decode(raw), model)
        raw["particle"] = "keira-particles-../../system.json"
        XCTAssertNil(Model.decode(raw))
        raw = asset.object
        raw["keiraparticles"] = String(repeating: " ", count: 8193)
        XCTAssertNil(Model.decode(raw))
        var invalid = model
        invalid.capacity = 2049
        XCTAssertThrowsError(try EditorSceneAsset(components: invalid))
        raw["keiraparticles"] = String(decoding: try JSONEncoder().encode(invalid), as: UTF8.self)
        XCTAssertNil(Model.decode(raw))
        invalid = model
        invalid.lifetime = .init(3, 2)
        XCTAssertThrowsError(try invalid.validate())
        invalid = model
        invalid.fadeOut = 0
        XCTAssertThrowsError(try invalid.validate())
        invalid = model
        invalid.turbulence = .nan
        XCTAssertThrowsError(try invalid.validate())
        invalid = model
        invalid.childBurst = 25
        XCTAssertThrowsError(try invalid.validate())
        var particles = EditorSceneParticles(object: asset.object)
        particles.fields[.lifetime]?.values = [0]
        XCTAssertThrowsError(try particles.validateComponents())
        particles.enabled?.values = [0]
        XCTAssertNoThrow(try particles.validateComponents())
    }
}
