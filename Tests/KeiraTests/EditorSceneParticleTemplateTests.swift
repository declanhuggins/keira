import XCTest
@testable import Keira

final class EditorSceneParticleTemplateTests: XCTestCase {
    typealias Object = [String: Any]

    func testEveryEmitterSurvivesPublicationAndIndependentEdits() throws {
        try withTemporaryDirectory { directory in
            let root = directory.resolvingSymlinksInPath()
            let source = try EditorSceneCopy(title: "Particles", width: 1920, height: 1080, background: 0)
            for preset in EditorSceneParticleTemplate.allCases {
                let asset = try EditorSceneAsset(particle: preset, canvas: source.scene.size)
                var layer = source.scene.newLayer(id: 1, objectID: 2, asset: asset)
                XCTAssertEqual(layer.kind, "particle")
                XCTAssertNil(layer.dimensions)
                XCTAssertNil(layer.text)
                XCTAssertNotNil(layer.particles.color)
                layer.particles.fields[.count]?.values = [0.5]
                layer.particles.fields[.speed]?.values = [1.3]
                var second = layer
                second.id = 2
                second.objectID = 3
                second.particles.fields[.count]?.values = [2]
                XCTAssertEqual(try EditorSceneAsset.validate([asset, asset]).count, 1)
                let saved = try source.publish(source.scene.layers + [layer, second], title: preset.rawValue, into: root)
                let copy = try EditorSceneCopy(saved)
                let reopened = copy.scene.layers
                XCTAssertEqual(reopened[1].particles.fields[.count]?.values, [0.5])
                XCTAssertEqual(reopened[1].particles.fields[.speed]?.values, [1.3])
                XCTAssertEqual(reopened[2].particles.fields[.count]?.values, [2])
                XCTAssertEqual(reopened[1].particles.color?.values, layer.particles.color?.values)
                let next = try copy.publish(reopened, title: "Revision", into: root)
                try FileManager.default.removeItem(at: saved.directoryURL)
                let data = try XCTUnwrap(ScenePackageExtractor().data(forEntryNamed: "scene.json",
                                                                       in: XCTUnwrap(next.scenePackageURL)))
                let scene = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
                let entries = try XCTUnwrap(scene["objects"] as? [Object])
                let systemPath = try XCTUnwrap(entries[1]["particle"] as? String)
                XCTAssertEqual(systemPath, entries[2]["particle"] as? String)
                let base = next.directoryURL
                func read(_ path: String) throws -> Object {
                    let json = try Data(contentsOf: base.appendingPathComponent(path))
                    return try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Object)
                }
                let system = try read(systemPath)
                XCTAssertEqual(system["maxcount"] as? Int, 768)
                let emitter = try XCTUnwrap((system["emitter"] as? [Object])?.first)
                XCTAssertEqual(emitter["name"] as? String, "boxrandom")
                XCTAssertGreaterThan(try XCTUnwrap(emitter["rate"] as? Int), 0)
                let operators = try XCTUnwrap(system["operator"] as? [Object])
                XCTAssertEqual(operators.contains { $0["name"] as? String == "controlpointattract" }, preset == .fireflies)
                let material = try read(XCTUnwrap(system["material"] as? String))
                let pass = try XCTUnwrap((material["passes"] as? [Object])?.first)
                XCTAssertEqual(pass["shader"] as? String, "genericparticle")
                let texture = try XCTUnwrap((pass["textures"] as? [String])?.first)
                let bytes = try Data(contentsOf: base.appendingPathComponent(texture))
                XCTAssertEqual(try EditorMedia.imageSize(bytes).height, 48)
            }
        }
    }

    func testInvalidCanvasRejectedBeforeWritingEmitter() {
        XCTAssertThrowsError(try EditorSceneAsset(particle: .snow, canvas: .zero))
        XCTAssertThrowsError(try EditorSceneAsset(particle: .rain, canvas: CGSize(width: 100, height: 65537)))
    }
}
